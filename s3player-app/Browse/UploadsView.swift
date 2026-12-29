//
//  UploadsView.swift
//  s3player-app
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
            .navigationBarTitleDisplayMode(.inline)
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
                            UploadRow(entry: entry, isNowPlaying: isNowPlaying(entry))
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

    /// Not once it is completed, or when it could not be loaded or played: the
    /// row then says where it was left.
    private func isNowPlaying(_ entry: ListedUpload) -> Bool {
        playback.currentTrackID == .upload(entry.key)
            && playback.sessionState == .active
            && !playback.replayConfirmNeeded
            && !playback.player.playbackUnsupported
            && playback.loadError == nil
    }

    /// An upload has no page of its own: it is played, or shown playing.
    private func open(_ upload: Upload) {
        if playback.currentTrackID == .upload(upload.key) {
            playback.expand()
        } else {
            playback.play(.upload(upload))
        }
    }

    /// `quietly` keeps what is on screen when the request fails.
    private func load(quietly: Bool = false) async {
        guard let client = APIClient(auth: auth) else {
            state = .failed("Not signed in.")
            return
        }
        if case .loaded = state {} else { state = .loading }
        do {
            state = .loaded(try await client.listUploads())
        } catch APIError.unauthorized {
            auth.logout()
        } catch {
            // Cancelled with the page, or by a pull that was let go.
            if Task.isCancelled { return }
            if quietly, case .loaded = state { return }
            state = .failed(errorMessage(error))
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
    let isNowPlaying: Bool

    var body: some View {
        HStack(spacing: 12) {
            VStack(alignment: .leading, spacing: 6) {
                Text(entry.filename)
                    .font(.body)
                    .lineLimit(2)
                Text(entry.upload.uploadedText)
                    .font(.caption.monospacedDigit())
                    .foregroundStyle(.secondary)
                statusView
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            if !isNowPlaying {
                Image(systemName: "play.fill")
                    .foregroundStyle(.tint)
                    .accessibilityHidden(true)
            }
        }
        .padding(.vertical, 2)
        .contentShape(Rectangle())
        // Else it starts at the text of the Now Playing label.
        .alignmentGuide(.listRowSeparatorLeading) { $0[.leading] }
    }

    @ViewBuilder
    private var statusView: some View {
        if isNowPlaying {
            Label("Now Playing", systemImage: "waveform")
                .font(.caption.weight(.semibold))
                .foregroundStyle(.tint)
                .padding(.horizontal, 8)
                .padding(.vertical, 4)
                .background(Color.accentColor.opacity(0.15), in: Capsule())
        } else if entry.completed {
            let relative = entry.last_played_at.map(formatRelativeLastPlayed) ?? ""
            Text(relative.isEmpty ? "Completed" : "Completed · \(relative)")
                .font(.caption.monospacedDigit())
                .foregroundStyle(.secondary)
        } else if entry.position_ms > 0, let durationMs = entry.duration_ms, durationMs > 0 {
            VStack(alignment: .leading, spacing: 4) {
                ProgressView(
                    value: Double(min(entry.position_ms, durationMs)),
                    total: Double(durationMs)
                )
                .progressViewStyle(.linear)
                .frame(maxWidth: 180)
                Text("\(formatMs(entry.position_ms)) / \(formatMs(durationMs))")
                    .font(.caption2.monospacedDigit())
                    .foregroundStyle(.secondary)
            }
        }
    }
}
