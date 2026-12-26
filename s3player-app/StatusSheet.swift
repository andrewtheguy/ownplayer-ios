//
//  StatusSheet.swift
//  s3player-app
//

import SwiftUI

/// What this app is running and how it reaches the server, for telling what
/// is wrong when something is: the versions on both ends, when the server
/// last took a playback position from here, and the connection. Over P2P that
/// is the iroh connection's paths, direct or through a relay.
///
/// Everything shown is a snapshot, taken when the sheet opens and again by
/// Refresh. Nothing here watches the connection.
struct StatusSheet: View {
    @ObservedObject var auth: AuthViewModel
    let playback: PlaybackController

    @Environment(\.dismiss) private var dismiss
    @State private var snapshot: Snapshot?
    @State private var isRefreshing = false
    /// Counts presses of Refresh. Each one is a new run of the task that
    /// takes the snapshot, which ends with the sheet.
    @State private var refreshCount = 0

    private struct Snapshot {
        var serverVersion: String?
        /// Why there is no `serverVersion`.
        var serverError: String?
        var lastProgressSyncedAt: Date?
        var pendingProgressCount = 0
        var connection: P2PCore.Connection?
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
                        refreshCount += 1
                    } label: {
                        Label("Refresh", systemImage: "arrow.clockwise")
                    }
                    .disabled(isRefreshing)
                }
            }
            .task(id: refreshCount) { await refresh() }
        }
        #if os(macOS)
        .frame(minWidth: 480, minHeight: 460)
        #else
        .presentationDetents([.large])
        #endif
    }

    private var versionSection: some View {
        Section("Version") {
            LabeledContent("App", value: AppVersion.current)
            LabeledContent("Server", value: serverVersionText)
            if let error = snapshot?.serverError {
                Text(error)
                    .font(.footnote)
                    .foregroundStyle(.secondary)
            }
        }
    }

    private var serverVersionText: String {
        guard let snapshot else { return "…" }
        return snapshot.serverVersion ?? "Unavailable"
    }

    private var progressSection: some View {
        Section {
            LabeledContent("Last synced", value: lastSyncedText)
            if let pending = snapshot?.pendingProgressCount, pending > 0 {
                LabeledContent("Waiting to sync", value: pending.formatted())
            }
        } header: {
            Text("Progress")
        } footer: {
            Text("When the server last accepted a playback position from this app.")
        }
    }

    private var lastSyncedText: String {
        guard let snapshot else { return "…" }
        return snapshot.lastProgressSyncedAt?.formatted(date: .abbreviated, time: .standard)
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
                if let connection = snapshot?.connection {
                    if connection.paths.isEmpty {
                        Text("No path. The app connects when it next sends a request.")
                            .font(.footnote)
                            .foregroundStyle(.secondary)
                    } else {
                        ForEach(connection.paths, id: \.display) { path in
                            ConnectionPathRow(path: path)
                        }
                    }
                }
            } header: {
                Text("Connection (P2P)")
            } footer: {
                // Short enough for one line on the Mac, where a footer does
                // not wrap.
                Text("Taken just now. Direct is peer-to-peer; Relay goes through an iroh relay.")
            }
        }
    }

    private var stateText: String {
        guard let snapshot else { return "…" }
        switch snapshot.connection?.state {
        case .connected: return "Connected"
        case .connecting: return "Connecting"
        case .unreachable: return "Unreachable"
        case nil: return "Not started"
        }
    }

    private func refresh() async {
        isRefreshing = true
        defer { isRefreshing = false }
        var next = Snapshot()
        if let client = APIClient(auth: auth) {
            do {
                next.serverVersion = try await client.status().version
            } catch APIError.unauthorized {
                // Not once the sheet is closed: the sign-in may be another
                // one by then.
                if !Task.isCancelled { auth.logout() }
                return
            } catch {
                next.serverError = (error as? APIError)?.errorDescription
                    ?? error.localizedDescription
            }
        } else {
            next.serverError = "Not connected."
        }
        // After the request, so the paths are those of the connection it
        // just used.
        next.connection = await auth.p2pConnection()
        next.lastProgressSyncedAt = playback.lastProgressSyncedAt
        next.pendingProgressCount = playback.pendingProgressCount
        // A closed sheet's request fails as cancelled, which is not news.
        guard !Task.isCancelled else { return }
        snapshot = next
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
