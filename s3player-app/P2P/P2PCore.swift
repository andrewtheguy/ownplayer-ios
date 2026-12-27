//
//  P2PCore.swift
//  s3player-app
//

import Foundation
import Network

/// The P2P transport (experimental): reaches the server by its iroh endpoint
/// ID instead of a URL, through the Rust client core (Packages/S3PlayerP2P,
/// declared in s3player_p2p.h).
///
/// A started session is a loopback HTTP bridge: every request the app sends to
/// `http://127.0.0.1:<port>` travels to the server over iroh, and is otherwise
/// the request it would send to a URL, with the same sign-in and the same
/// bearer token. So nothing else in the app knows which transport is in use:
/// `APIClient` and `AudioDownloader` are given the bridge's address as the host.
///
/// A session runs under an iroh key the caller gives it. The server does not
/// tell clients apart by it, so it is nothing to set up or to guard: the app
/// makes one for a sign-in and starts every session of that sign-in with it.
///
/// The core's calls block, and only one may run on a session at a time, so
/// they all go through one serial queue, off the main thread.
nonisolated final class P2PCore: @unchecked Sendable {
    enum Failure: Error, LocalizedError {
        case start(String)

        var errorDescription: String? {
            switch self {
            case .start(let message): return "Could not start P2P: \(message)"
            }
        }
    }

    /// Where the session's connection stands, how long it has been up and
    /// how it reaches the server, at one moment: the core's
    /// `s3player_p2p_connection`.
    nonisolated struct Connection: Decodable, Sendable {
        nonisolated enum State: String, Decodable, Sendable {
            case connecting, connected, unreachable
            /// A quiet session let its connection go; the next request
            /// connects.
            case idle
        }

        nonisolated struct Path: Decodable, Sendable {
            nonisolated enum Kind: String, Decodable, Sendable {
                /// Peer to peer.
                case direct
                /// Through an iroh relay.
                case relay
                case other
            }

            let kind: Kind
            /// A line to show: "Direct 192.0.2.7:52186 (rtt 12ms)".
            let display: String
            /// Whether traffic goes over this path now.
            let selected: Bool
        }

        let state: State
        /// How long the connection has been up; nil unless connected.
        let connectedFor: Duration?
        /// How long the last connection that ended was up, from when it was
        /// made to when it closed; nil when none has ended in this session.
        /// A session started again knows nothing of the one before it.
        let previousConnectedFor: Duration?
        /// Every open path; empty unless connected.
        let paths: [Path]

        private enum CodingKeys: String, CodingKey {
            case state, paths
            case connectedMilliseconds = "connected_ms"
            case previousConnectedMilliseconds = "previous_connected_ms"
        }

        init(from decoder: Decoder) throws {
            let container = try decoder.container(keyedBy: CodingKeys.self)
            state = try container.decode(State.self, forKey: .state)
            paths = try container.decode([Path].self, forKey: .paths)
            let milliseconds = { (key: CodingKeys) in
                try container.decode(Int64?.self, forKey: key).map(Duration.milliseconds)
            }
            connectedFor = try milliseconds(.connectedMilliseconds)
            previousConnectedFor = try milliseconds(.previousConnectedMilliseconds)
        }
    }

    /// Everything below is touched on this queue only.
    private let queue = DispatchQueue(label: "s3player.p2p")
    private var session: OpaquePointer?
    private var pathMonitor: NWPathMonitor?
    /// See `setQuiet`. Kept here, and not only in the session, so that a
    /// session started in place of another is as quiet as that one was told
    /// to be.
    private var quiet = false

    /// Whether `text` has the form of an endpoint ID: 64 hex characters.
    static func isEndpointID(_ text: String) -> Bool {
        s3player_p2p_is_endpoint_id(text)
    }

    /// A new key to start sessions with: 64 hex characters.
    static func generateSecretKey() -> String {
        // Null only for text with a NUL in it, which hex never has.
        let text = s3player_p2p_generate_secret_key()!
        defer { s3player_p2p_free_string(text) }
        return String(cString: text)
    }

    /// Start a session towards `serverID` under `secretKey`, replacing any
    /// running one, and return the address its bridge listens at. The server is not contacted
    /// yet: requests connect on demand, and `waitConnected` does it now.
    func start(serverID: String, secretKey: String) async throws -> URL {
        // The Mac may look the server up on the local network; iOS gives an
        // app no mDNS without a special entitlement, and the core ignores the
        // flag there anyway.
        #if os(macOS)
        let mdns = true
        #else
        let mdns = false
        #endif
        let port: Result<UInt16, Failure> = await run {
            self.stopSession()
            s3player_p2p_init_logging()
            var error: UnsafeMutablePointer<CChar>?
            guard let session = s3player_p2p_start(serverID, secretKey, mdns, &error) else {
                let message = error.map { String(cString: $0) } ?? "unknown error"
                s3player_p2p_free_string(error)
                return .failure(.start(message))
            }
            self.session = session
            if self.quiet {
                s3player_p2p_set_quiet(session, true)
            }
            self.watchNetwork()
            return .success(s3player_p2p_port(session))
        }
        // A literal loopback address and a port always make a URL.
        return URL(string: "http://127.0.0.1:\(try port.get())")!
    }

    /// Connect to the server now and say whether that worked within `timeout`.
    func waitConnected(timeout: TimeInterval) async -> Bool {
        let milliseconds = UInt32(max(0, timeout) * 1000)
        return await run {
            guard let session = self.session else { return false }
            return Int(s3player_p2p_wait_connected(session, milliseconds)) == Int(S3PLAYER_P2P_CONNECTED)
        }
    }

    /// Make the session quiet, or end that. Kept up, a connection sends a
    /// packet every few seconds, which keeps a phone's radio awake. A quiet
    /// session lets its connection go once nothing has used it for a moment,
    /// and makes it again for the next request, which waits for that. Ending
    /// the quiet connects nothing by itself: `waitConnected` does.
    func setQuiet(_ quiet: Bool) async {
        await run {
            self.quiet = quiet
            if let session = self.session {
                s3player_p2p_set_quiet(session, quiet)
            }
        }
    }

    /// A snapshot of the connection, for the status sheet; nil without a
    /// session. It neither connects nor waits for a connection being made.
    func connection() async -> Connection? {
        await run {
            guard let session = self.session,
                  let text = s3player_p2p_connection(session) else { return nil }
            defer { s3player_p2p_free_string(text) }
            return try? JSONDecoder().decode(Connection.self, from: Data(String(cString: text).utf8))
        }
    }

    func stop() async {
        await run { self.stopSession() }
    }

    private func stopSession() {
        pathMonitor?.cancel()
        pathMonitor = nil
        s3player_p2p_stop(session)
        session = nil
    }

    /// iroh notices most network changes itself, but not all of them on iOS,
    /// so it is told about each one.
    private func watchNetwork() {
        let monitor = NWPathMonitor()
        // Called once right away with the current path, which is harmless.
        monitor.pathUpdateHandler = { [weak self] _ in
            guard let self, let session = self.session else { return }
            s3player_p2p_network_changed(session)
        }
        // On the session's own queue, so it never overlaps another call.
        monitor.start(queue: queue)
        pathMonitor = monitor
    }

    private func run<T: Sendable>(_ work: @escaping @Sendable () -> T) async -> T {
        await withCheckedContinuation { continuation in
            queue.async { continuation.resume(returning: work()) }
        }
    }
}
