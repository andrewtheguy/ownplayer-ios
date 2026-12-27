//
//  StatusSheet.swift
//  s3player-app
//

import SwiftUI

/// What this app is running and how it reaches the server, for telling what
/// is wrong when something is: the versions on both ends, when the server
/// last took a playback position from here, and the connection. Over P2P that
/// is how long the iroh connection has been up, or how long the one before
/// was while there is none, and its paths, direct or through a relay.
///
/// Everything shown is a snapshot, and nothing here watches the connection.
/// The three sections come from three places (the server, this app's own
/// record of its saves, and the P2P session), so each has a button that takes
/// its snapshot again, and Refresh takes all three. Reading the saves or the
/// paths changes nothing else. Asking the server also reads the paths again,
/// because a request is the one thing here that can change them.
struct StatusSheet: View {
    @ObservedObject var auth: AuthViewModel
    let playback: PlaybackController

    @Environment(\.dismiss) private var dismiss
    @State private var server: Server?
    @State private var progress: SyncedProgress?
    @State private var connection: Connection?
    @State private var isAskingServer = false
    /// Count the times the server, and the P2P session, were asked for. Each
    /// count is the identity of a task that does the asking, which ends with
    /// the sheet.
    @State private var serverRefreshes = 0
    @State private var connectionRefreshes = 0

    /// What the server said of itself.
    private struct Server {
        var version: String?
        /// Why there is no `version`.
        var error: String?
    }

    private struct SyncedProgress {
        var lastSyncedAt: Date?
        var pendingCount = 0
    }

    private struct Connection {
        /// Nil when no P2P session has been started.
        var p2p: P2PCore.Connection?
        var takenAt: Date
    }

    var body: some View {
        NavigationStack {
            List {
                versionSection
                progressSection
                connectionSection
            }
            .navigationTitle("Status")
            #if os(iOS)
            .navigationBarTitleDisplayMode(.inline)
            #endif
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Done") { dismiss() }
                }
                ToolbarItem(placement: .primaryAction) {
                    Button {
                        serverRefreshes += 1
                        connectionRefreshes += 1
                        readProgress()
                    } label: {
                        Label("Refresh", systemImage: "arrow.clockwise")
                    }
                    .disabled(isAskingServer)
                }
            }
            .task(id: serverRefreshes) { await askServer() }
            .task(id: connectionRefreshes) { await readConnection() }
            .onAppear { readProgress() }
        }
        #if os(macOS)
        .frame(minWidth: 480, minHeight: 460)
        #else
        .presentationDetents([.large])
        #endif
    }

    private var versionSection: some View {
        Section {
            LabeledContent("App", value: AppVersion.current)
            LabeledContent("Server", value: serverVersionText)
            if let error = server?.error {
                Text(error)
                    .font(.footnote)
                    .foregroundStyle(.secondary)
            }
        } header: {
            SectionHeader(title: "Version", refreshLabel: "Ask the server again") {
                serverRefreshes += 1
            }
            .disabled(isAskingServer)
        }
    }

    private var serverVersionText: String {
        // The dots also while it is asked again, so a press shows.
        guard let server, !isAskingServer else { return "…" }
        return server.version ?? "Unavailable"
    }

    private var progressSection: some View {
        Section {
            LabeledContent("Last synced", value: lastSyncedText)
            if let pending = progress?.pendingCount, pending > 0 {
                LabeledContent("Waiting to sync", value: pending.formatted())
            }
        } header: {
            SectionHeader(title: "Progress", refreshLabel: "Read the last sync again") {
                readProgress()
            }
        } footer: {
            Text("When the server last accepted a playback position from this app.")
        }
    }

    private var lastSyncedText: String {
        guard let progress else { return "…" }
        return progress.lastSyncedAt?.formatted(date: .abbreviated, time: .standard)
            ?? "Not yet"
    }

    @ViewBuilder
    private var connectionSection: some View {
        switch auth.mode {
        case .url:
            Section("Connection") {
                ValueRow(title: "API URL", value: auth.host ?? "None")
            }
        case .p2p:
            Section {
                ValueRow(title: "Server endpoint ID", value: auth.p2pServerID ?? "None")
                LabeledContent("State", value: stateText)
                if let p2p = connection?.p2p {
                    // The previous connection's time only while there is no
                    // connection to show the time of.
                    if let connectedFor = p2p.connectedFor {
                        LabeledContent("Connected for", value: durationText(connectedFor))
                    } else if let previous = p2p.previousConnectedFor {
                        LabeledContent("Previous connection", value: durationText(previous))
                    }
                    if p2p.paths.isEmpty {
                        Text("No path. The app connects when it next sends a request.")
                            .font(.footnote)
                            .foregroundStyle(.secondary)
                    } else {
                        ForEach(p2p.paths, id: \.display) { path in
                            ConnectionPathRow(path: path)
                        }
                    }
                }
            } header: {
                SectionHeader(title: "Connection (P2P)", refreshLabel: "Read the paths again") {
                    connectionRefreshes += 1
                }
            } footer: {
                // Short enough for one line on the Mac, where a footer does
                // not wrap.
                Text("Taken at \(takenAtText). Direct is peer-to-peer; Relay is an iroh relay.")
            }
        }
    }

    private var takenAtText: String {
        connection?.takenAt.formatted(date: .omitted, time: .standard) ?? "…"
    }

    /// "2h 5m 9s", to the second: as of the snapshot, it does not count on.
    private func durationText(_ duration: Duration) -> String {
        duration.formatted(.units(
            allowed: [.days, .hours, .minutes, .seconds],
            width: .narrow
        ))
    }

    private var stateText: String {
        guard let connection else { return "…" }
        switch connection.p2p?.state {
        case .connected: return "Connected"
        case .connecting: return "Connecting"
        case .unreachable: return "Unreachable"
        case .idle: return "Idle"
        case nil: return "Not started"
        }
    }

    /// Asks the server for its version. Over P2P the paths are read again
    /// after it, since they are then those of the connection the request
    /// just used, which it may have had to open.
    private func askServer() async {
        isAskingServer = true
        defer { isAskingServer = false }
        var next = Server()
        if let client = APIClient(auth: auth) {
            do {
                next.version = try await client.status().version
            } catch APIError.unauthorized {
                // Not once the sheet is closed: the sign-in may be another
                // one by then.
                if !Task.isCancelled { auth.logout() }
                return
            } catch {
                next.error = (error as? APIError)?.errorDescription
                    ?? error.localizedDescription
            }
        } else {
            next.error = "Not connected."
        }
        // A closed sheet's request fails as cancelled, which is not news.
        guard !Task.isCancelled else { return }
        server = next
        await readConnection()
    }

    /// Reads what the app has recorded of its own saves. Nothing is asked of
    /// the server.
    private func readProgress() {
        progress = SyncedProgress(
            lastSyncedAt: playback.lastProgressSyncedAt,
            pendingCount: playback.pendingProgressCount
        )
    }

    /// Reads the P2P session's state and paths as they are. It sends nothing,
    /// so it neither opens a connection nor waits for one.
    private func readConnection() async {
        guard auth.mode == .p2p else { return }
        let p2p = await auth.p2pConnection()
        guard !Task.isCancelled else { return }
        connection = Connection(p2p: p2p, takenAt: Date())
    }
}

/// A section's title with a button that takes that section's snapshot again.
private struct SectionHeader: View {
    let title: String
    /// What the button does, for VoiceOver and the Mac's tooltip.
    let refreshLabel: String
    let refresh: () -> Void

    var body: some View {
        HStack {
            Text(title)
            Spacer()
            Button(action: refresh) {
                Image(systemName: "arrow.clockwise")
            }
            .buttonStyle(.borderless)
            .accessibilityLabel(refreshLabel)
            .help(refreshLabel)
        }
    }
}

/// `text` with a place to break a line after every separator and every eighth
/// character of a longer run. An address or an ID then wraps where it reads
/// well, and without the hyphen that a break inside a word is drawn with,
/// which in an address looks like part of it. For showing only: the breaks
/// are characters, so the result is not the value.
private func wrappable(_ text: String) -> String {
    var result = ""
    var run = 0
    for character in text {
        result.append(character)
        run = character.isLetter || character.isNumber ? run + 1 : 0
        // Not after an opening bracket, which belongs to what follows it.
        if run % 8 == 0, character != "(", character != "[" { result.append("\u{200B}") }
    }
    return result
}

/// A title over a value too long for one line: a URL or an endpoint ID.
/// Copied from its context menu.
private struct ValueRow: View {
    let title: String
    let value: String

    var body: some View {
        VStack(alignment: .leading, spacing: 3) {
            Text(title)
            Text(wrappable(value))
                .font(.system(.footnote, design: .monospaced))
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
        .padding(.vertical, 2)
        .contextMenu {
            Button {
                copy(value)
            } label: {
                Label("Copy", systemImage: "doc.on.doc")
            }
        }
    }

    private func copy(_ text: String) {
        #if os(macOS)
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(text, forType: .string)
        #else
        UIPasteboard.general.string = text
        #endif
    }
}

/// One path: a dot coloured by its transport, the path's line, and an
/// "active" pill on the path traffic goes over.
private struct ConnectionPathRow: View {
    let path: P2PCore.Connection.Path

    var body: some View {
        HStack(spacing: 10) {
            Circle()
                .fill(dotColor)
                .frame(width: 8, height: 8)
            Text(wrappable(path.display))
                .font(.system(.footnote, design: .monospaced))
                .fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 8)
            if path.selected {
                Text("active")
                    .font(.caption2.weight(.semibold))
                    .padding(.horizontal, 7)
                    .padding(.vertical, 2)
                    .background(Color.green.opacity(0.15), in: Capsule())
                    .foregroundStyle(.green)
            }
        }
        .padding(.vertical, 2)
    }

    private var dotColor: Color {
        switch path.kind {
        case .direct: return .green
        case .relay: return .orange
        case .other: return .gray
        }
    }
}
