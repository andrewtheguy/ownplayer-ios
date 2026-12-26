//
//  AuthViewModel.swift
//  s3player-app
//
//  Created by it3 on 5/1/26.
//

import Combine
import Foundation

/// How the app reaches the server: by URL, or over P2P (experimental) by the
/// server's iroh endpoint ID. Sign-in is the same either way, with the site
/// password; only the address differs.
enum ConnectionMode: String, CaseIterable, Identifiable {
    case url
    case p2p

    var id: String { rawValue }

    var title: String {
        switch self {
        case .url: return "API URL"
        case .p2p: return "P2P (experimental)"
        }
    }
}

@MainActor
final class AuthViewModel: ObservableObject {
    /// The mode the sign-in screen shows, and the one a session was made in.
    @Published var mode: ConnectionMode
    @Published var hostText: String
    /// The server's endpoint ID, for P2P.
    @Published var serverIDText: String
    @Published var passwordText = ""
    @Published private(set) var token: String?
    @Published private(set) var host: String?
    @Published private(set) var isLoggingIn = false
    @Published private(set) var errorMessage: String?
    @Published private(set) var isValidatingPlayerSession = false
    @Published private(set) var playerSessionValidationError: String?
    @Published private(set) var playerSessionToken: String?
    /// P2P only: the bridge of a signed-in session is being started, or could
    /// not be. Until it is up there is no host to send a request to.
    @Published private(set) var isStartingP2P = false
    @Published private(set) var p2pStartError: String?

    private let defaults: UserDefaults
    private let session: URLSession
    private let p2p = P2PCore()
    /// The endpoint ID of the signed-in P2P session.
    private(set) var p2pServerID: String?
    private var p2pStartTask: Task<Void, Never>?
    #if os(iOS)
    private var isInBackground = false
    /// Since when the app has been in the background with nothing playing,
    /// which is when iOS may suspend it.
    private var idleInBackgroundSince: Date?
    /// A shorter time idle in the background than this leaves the P2P session
    /// as it is: iOS does not suspend an app that quickly.
    private static let p2pRestartAfterBackground: TimeInterval = 30
    #endif
    /// How long sign-in waits for the server over P2P. A first connection goes
    /// through address lookup and a relay, which takes a few seconds.
    private static let p2pConnectTimeout: TimeInterval = 20
    private var heartbeatTask: Task<Void, Never>?
    private var launchValidationTask: Task<Void, Never>?
    private static let heartbeatInterval: UInt64 = 30 * 1_000_000_000
    private static let launchValidateTimeout: UInt64 = 8 * 1_000_000_000

    private struct LaunchValidateTimedOut: Error {}

    private enum Keys {
        static let mode = "auth.mode"
        static let host = "auth.host"
        static let p2pServerID = "auth.p2p.serverID"
        static let p2pSecretKey = "auth.p2p.secretKey"
        static let token = "auth.token"
        static let playerSessionToken = "auth.playerSessionToken"
    }

    func setPlayerSessionToken(_ newValue: String?) {
        playerSessionToken = newValue
        if let newValue {
            defaults.set(newValue, forKey: Keys.playerSessionToken)
        } else {
            defaults.removeObject(forKey: Keys.playerSessionToken)
        }
    }

    deinit {
        heartbeatTask?.cancel()
        launchValidationTask?.cancel()
        p2pStartTask?.cancel()
    }

    init(defaults: UserDefaults = .standard, session: URLSession = .shared) {
        self.defaults = defaults
        self.session = session

        let storedMode = defaults.string(forKey: Keys.mode).flatMap(ConnectionMode.init) ?? .url
        let storedHost = defaults.string(forKey: Keys.host)
        let storedServerID = defaults.string(forKey: Keys.p2pServerID)
        let storedToken = defaults.string(forKey: Keys.token)
        let storedPlayerToken = defaults.string(forKey: Keys.playerSessionToken)

        self.mode = storedMode
        self.hostText = storedHost ?? ""
        self.serverIDText = storedServerID ?? ""
        self.token = storedToken
        self.playerSessionToken = storedPlayerToken

        self.host = storedMode == .url ? storedHost : nil

        switch storedMode {
        case .url:
            // Block UI on a launch-time validate so a stale rehydrated player session token resolves before any browse / playback action runs.
            if storedHost != nil, storedToken != nil, storedPlayerToken != nil {
                startLaunchValidation()
            }
        case .p2p:
            // The host is the bridge's address, which is new with every start:
            // nothing can be sent, the launch validation included, before
            // startP2P has set it.
            self.p2pServerID = storedServerID
            if storedServerID != nil, storedToken != nil {
                startP2P()
            }
        }

        startHeartbeat()
    }

    /// The iroh key the signed-in P2P session runs under, kept until sign-out,
    /// so that every start of the session (each launch, each return from the
    /// background) is the same endpoint instead of a new one. It only saves
    /// making keys over and over. The server does not know clients by it, so
    /// it is stored like the rest of the sign-in and not guarded as a secret.
    ///
    /// Signing in stores the key it succeeded with. One is made here only for
    /// a sign-in that came without, which is one given as launch arguments.
    private func p2pSecretKey() -> String {
        if let stored = defaults.string(forKey: Keys.p2pSecretKey) { return stored }
        let key = P2PCore.generateSecretKey()
        defaults.set(key, forKey: Keys.p2pSecretKey)
        return key
    }

    func retryPlayerSessionValidation() {
        guard playerSessionToken != nil else {
            playerSessionValidationError = nil
            return
        }
        startLaunchValidation()
    }

    func clearAndContinuePlayerSession() {
        launchValidationTask?.cancel()
        launchValidationTask = nil
        setPlayerSessionToken(nil)
        isValidatingPlayerSession = false
        playerSessionValidationError = nil
    }

    private func startLaunchValidation() {
        launchValidationTask?.cancel()
        isValidatingPlayerSession = true
        playerSessionValidationError = nil
        launchValidationTask = Task { await self.validateStoredPlayerSession() }
    }

    func validateStoredPlayerSession() async {
        defer { isValidatingPlayerSession = false }
        if mode == .p2p {
            // Connecting over P2P can take longer than the validation's own
            // timeout allows, which is for the server's answer. So it is done
            // first; when it fails, the request below fails at once and says so.
            _ = await p2p.waitConnected(timeout: Self.p2pConnectTimeout)
        }
        guard let client = APIClient(auth: self),
              let playerToken = playerSessionToken else { return }
        do {
            try await withThrowingTaskGroup(of: Void.self) { group in
                group.addTask {
                    try await client.validateSession(playerToken: playerToken)
                }
                group.addTask {
                    try await Task.sleep(nanoseconds: Self.launchValidateTimeout)
                    throw LaunchValidateTimedOut()
                }
                try await group.next()
                group.cancelAll()
            }
            playerSessionValidationError = nil
        } catch is LaunchValidateTimedOut {
            playerSessionValidationError = "The server didn't respond in time."
        } catch APIError.sessionDisplaced {
            // Authoritative "stale" signal — clear silently and proceed; no need to prompt.
            setPlayerSessionToken(nil)
            playerSessionValidationError = nil
        } catch APIError.unauthorized {
            logout()
            playerSessionValidationError = nil
        } catch APIError.unsupportedAPIVersion {
            // APIClient has already ended the session.
            playerSessionValidationError = nil
        } catch {
            playerSessionValidationError = (error as? APIError)?.errorDescription
                ?? error.localizedDescription
        }
    }

    private func startHeartbeat() {
        heartbeatTask?.cancel()
        heartbeatTask = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(nanoseconds: Self.heartbeatInterval)
                if Task.isCancelled { return }
                await self?.heartbeatValidate()
            }
        }
    }

    private func heartbeatValidate() async {
        guard let client = APIClient(auth: self),
              let playerToken = playerSessionToken else { return }
        do {
            try await client.validateSession(playerToken: playerToken)
        } catch APIError.sessionDisplaced {
            setPlayerSessionToken(nil)
        } catch APIError.unauthorized {
            logout()
        } catch {
            // Transient: keep token; the next tick retries.
        }
    }

    /// Signed in. Over P2P that is so before there is a host: see
    /// `isStartingP2P`.
    var isAuthenticated: Bool {
        guard token != nil else { return false }
        switch mode {
        case .url: return host != nil
        case .p2p: return p2pServerID != nil
        }
    }

    func login() async {
        // The password field's submit is not disabled while signing in, and
        // two sign-ins at once would share, and stop, one P2P session.
        guard !isLoggingIn else { return }
        switch mode {
        case .url: await loginWithURL()
        case .p2p: await loginWithP2P()
        }
    }

    private func loginWithURL() async {
        let trimmedHost = hostText.trimmingCharacters(in: .whitespacesAndNewlines)
        let password = passwordText

        guard let baseURL = parsedHost(trimmedHost) else {
            errorMessage = "Enter a valid https:// host URL."
            return
        }
        guard !password.isEmpty else {
            errorMessage = "Enter the site password."
            return
        }

        isLoggingIn = true
        errorMessage = nil
        defer { isLoggingIn = false }

        guard let token = await requestToken(baseURL: baseURL, password: password) else { return }
        await p2p.stop()
        p2pServerID = nil
        defaults.removeObject(forKey: Keys.p2pSecretKey)
        defaults.set(ConnectionMode.url.rawValue, forKey: Keys.mode)
        defaults.set(baseURL.absoluteString, forKey: Keys.host)
        defaults.set(token, forKey: Keys.token)
        self.host = baseURL.absoluteString
        self.token = token
        passwordText = ""
    }

    private func loginWithP2P() async {
        let serverID = serverIDText.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        let password = passwordText

        guard P2PCore.isEndpointID(serverID) else {
            errorMessage = "Enter the server's endpoint ID: 64 letters and digits, as the server prints it."
            return
        }
        guard !password.isEmpty else {
            errorMessage = "Enter the site password."
            return
        }

        isLoggingIn = true
        errorMessage = nil
        defer { isLoggingIn = false }

        // A key for this attempt, kept only if it signs in: a server that
        // turned the sign-in down, or another one tried next, does not see
        // the same endpoint again.
        let secretKey = P2PCore.generateSecretKey()
        let baseURL: URL
        do {
            baseURL = try await p2p.start(serverID: serverID, secretKey: secretKey)
        } catch {
            errorMessage = error.localizedDescription
            return
        }
        // Checked first, so an unreachable server is reported as that and not
        // as whatever the sign-in request fails with.
        guard await p2p.waitConnected(timeout: Self.p2pConnectTimeout) else {
            await p2p.stop()
            errorMessage = "Could not reach the server. Check the endpoint ID, and that the server is running with P2P enabled."
            return
        }
        guard let token = await requestToken(baseURL: baseURL, password: password) else {
            await p2p.stop()
            return
        }
        // The bridge's address is not kept: the next launch starts a new one,
        // under the same key.
        // (The stored host is the URL mode's, and stays for its field.)
        defaults.set(ConnectionMode.p2p.rawValue, forKey: Keys.mode)
        defaults.set(serverID, forKey: Keys.p2pServerID)
        defaults.set(secretKey, forKey: Keys.p2pSecretKey)
        defaults.set(token, forKey: Keys.token)
        serverIDText = serverID
        p2pServerID = serverID
        p2pStartError = nil
        self.host = baseURL.absoluteString
        self.token = token
        passwordText = ""
    }

    /// Bring up the bridge of the signed-in P2P session: at launch, on Retry,
    /// and when iOS may have closed the old one's sockets. The session's
    /// address changes, so the host does.
    func startP2P() {
        guard let serverID = p2pServerID, token != nil else { return }
        p2pStartTask?.cancel()
        // Only a first start holds the UI back: a restart has a host already,
        // and the requests made across it fail and are retried as on any
        // network blip.
        let isFirstStart = host == nil
        isStartingP2P = isFirstStart
        p2pStartError = nil
        let secretKey = p2pSecretKey()
        p2pStartTask = Task {
            do {
                let baseURL = try await p2p.start(serverID: serverID, secretKey: secretKey)
                guard !Task.isCancelled, p2pServerID == serverID else { return }
                host = baseURL.absoluteString
                isStartingP2P = false
                if isFirstStart, playerSessionToken != nil {
                    // As at a URL-mode launch: a rehydrated player session is
                    // checked before anything browses or plays. It connects
                    // first.
                    startLaunchValidation()
                } else {
                    // Dial now, so the first request does not wait for it.
                    // Whether it works is for the requests themselves to find
                    // out.
                    Task { [p2p] in _ = await p2p.waitConnected(timeout: Self.p2pConnectTimeout) }
                }
            } catch {
                guard !Task.isCancelled else { return }
                isStartingP2P = false
                // A failed restart leaves no session either: the old one was
                // stopped to make room, so its address is dead, and another
                // process could come to listen there. Without a host nothing
                // is sent, and the Retry screen shows.
                host = nil
                p2pStartError = error.localizedDescription
            }
        }
    }

    /// How the P2P session reaches the server right now, for the status
    /// sheet; nil without a session, which is always so in URL mode.
    func p2pConnection() async -> P2PCore.Connection? {
        await p2p.connection()
    }

    /// A P2P session does not survive iOS suspending the app: its sockets are
    /// closed under it, the bridge's listener included. iOS suspends an app
    /// that is in the background and plays nothing, so the three calls below
    /// follow when that is so, and when it ends after a real while (the app
    /// comes back, or playback is resumed from the lock screen) the session is
    /// started again. Playing audio keeps the app, and the session, which is
    /// saving progress, running.
    func sceneEnteredBackground(isPlaying: Bool) {
        #if os(iOS)
        isInBackground = true
        idleInBackgroundSince = isPlaying ? nil : Date()
        #endif
    }

    func sceneBecameActive() {
        #if os(iOS)
        isInBackground = false
        endBackgroundIdle()
        #endif
    }

    /// Playback started or stopped.
    func playbackChanged(isPlaying: Bool) {
        #if os(iOS)
        guard isInBackground else { return }
        if isPlaying {
            endBackgroundIdle()
        } else {
            idleInBackgroundSince = Date()
        }
        #endif
    }

    #if os(iOS)
    private func endBackgroundIdle() {
        defer { idleInBackgroundSince = nil }
        guard mode == .p2p, isAuthenticated,
              let idleInBackgroundSince,
              Date().timeIntervalSince(idleInBackgroundSince) >= Self.p2pRestartAfterBackground
        else { return }
        startP2P()
    }
    #endif

    /// Exchange the site password for the bearer token, the same request over
    /// a URL and over the P2P bridge. `nil` with `errorMessage` set on failure.
    private func requestToken(baseURL: URL, password: String) async -> String? {
        let url = APIClient.apiURL(host: baseURL, path: "auth/login")
        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        request.httpBody = try? JSONEncoder().encode(["password": password])

        do {
            let (data, response) = try await session.data(for: request)
            guard let http = response as? HTTPURLResponse else {
                errorMessage = "Unexpected response from server."
                return nil
            }

            switch http.statusCode {
            case 200:
                return try JSONDecoder().decode(TokenLoginResponse.self, from: data).token
            case 401:
                errorMessage = "Incorrect password."
            case 400:
                errorMessage = APIClient.unsupportedAPIVersionMessage
            case 422:
                errorMessage = "Invalid login request."
            default:
                errorMessage = "Login failed (HTTP \(http.statusCode))."
            }
        } catch {
            errorMessage = "Could not reach host: \(error.localizedDescription)"
        }
        return nil
    }

    func logout() {
        token = nil
        defaults.removeObject(forKey: Keys.token)
        setPlayerSessionToken(nil)
        passwordText = ""
        errorMessage = nil
        if mode == .p2p {
            // The endpoint ID stays in its field for the next sign-in, like
            // the host does; the session, its address and its key go.
            defaults.removeObject(forKey: Keys.p2pSecretKey)
            p2pStartTask?.cancel()
            p2pStartTask = nil
            p2pServerID = nil
            host = nil
            isStartingP2P = false
            p2pStartError = nil
            Task { [p2p] in await p2p.stop() }
        }
    }

    /// The server answered 400: it does not serve the API version this build
    /// speaks. That is not transient. It only changes when the app or the
    /// server is updated, so the session ends here and the sign-in screen says
    /// why. Nothing is kept to resume from.
    func endSessionForUnsupportedAPIVersion() {
        logout()
        errorMessage = APIClient.unsupportedAPIVersionMessage
    }

    private func parsedHost(_ text: String) -> URL? {
        guard
            let url = URL(string: text),
            let scheme = url.scheme?.lowercased(),
            scheme == "https" || scheme == "http",
            url.host != nil
        else {
            return nil
        }
        return url
    }

    private struct TokenLoginResponse: Decodable {
        let token: String
    }
}
