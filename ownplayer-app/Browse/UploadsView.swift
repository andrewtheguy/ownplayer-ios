//
//  UploadsView.swift
//  ownplayer-app
//

import SwiftUI

/// The audio files the user keeps on the server, newest first. They are added
/// and deleted from the desktop client and the website; here they are played.
struct UploadsView: View {
    @ObservedObject var auth: AuthViewModel
    @EnvironmentObject private var playback: PlaybackController
    @State private var state: LoadState<UploadsResponse> = .idle
    private static let refreshInterval: UInt64 = 15_000_000_000

    var body: some View {
        contentView
            .navigationTitle("Uploads")
            .task {
                await load()
                await refreshPeriodically()
            }
            .refreshable { await load() }
            // The rows show where each upload was left, which these two change.
            .onChange(of: playback.completionTick) { _, _ in
                Task { await load(quietly: true) }
            }
            .onChange(of: playback.currentTrackTick) { _, _ in
                Task { await load(quietly: true) }
            }
            .appToolbar(auth: auth)
    }

    @ViewBuilder
    private var contentView: some View {
        switch state {
        case .idle, .loading:
            ProgressView().controlSize(.large)
        case .failed(let message):
            ErrorStateView(message: message) { Task { await load() } }
        case .loaded(let response) where response.uploads.isEmpty:
            EmptyStateView(message: "Nothing uploaded yet. Files are added from the desktop app or the website.")
        case .loaded(let response):
            List {
                Section {
                    // The server lists the oldest first.
                    ForEach(response.uploads.reversed()) { entry in
                        Button {
                            open(entry.upload)
                        } label: {
                            UploadRow(
                                entry: entry,
                                isPlayingHere: playback.isPlayingHere(.upload(entry.key))
                            )
                        }
                        .buttonStyle(.plain)
                    }
                } footer: {
                    if response.truncated {
                        Text("There are more uploads than the server lists. The newest are not shown.")
                    }
                }
            }
        }
    }

    /// An upload has no page of its own: it is played, or shown playing. While
    /// another device has the session, the current one is picked anew too, for
    /// the take-over to play it.
    private func open(_ upload: Upload) {
        if playback.currentTrackID == .upload(upload.key), playback.sessionState != .displaced {
            playback.expand()
        } else {
            playback.play(.upload(upload))
        }
    }

    private func load(quietly: Bool = false) async {
        await loadPage(into: $state, auth: auth, quietly: quietly) { client in
            try await client.listUploads()
        }
    }

    private func refreshPeriodically() async {
        while !Task.isCancelled {
            try? await Task.sleep(nanoseconds: Self.refreshInterval)
            if Task.isCancelled { return }
            await load(quietly: true)
        }
    }
}

private struct UploadRow: View {
    let entry: ListedUpload
    let isPlayingHere: Bool

    var body: some View {
        HStack(spacing: 12) {
            VStack(alignment: .leading, spacing: 6) {
                Text(entry.filename)
                    .font(.body)
                    .lineLimit(2)
                Text(entry.upload.uploadedText)
                    .font(.caption.monospacedDigit())
                    .foregroundStyle(.secondary)
                PlayStateView(
                    isPlayingHere: isPlayingHere,
                    positionMs: entry.position_ms,
                    durationMs: entry.duration_ms,
                    completed: entry.completed,
                    lastPlayedAt: entry.last_played_at
                )
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            if !isPlayingHere {
                Image(systemName: "play.fill")
                    .foregroundStyle(.tint)
                    .accessibilityHidden(true)
            }
        }
        .padding(.vertical, 2)
        .contentShape(Rectangle())
        .rowSeparatorAtLeadingEdge()
    }
}
