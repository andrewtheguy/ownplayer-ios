//
//  EpisodesView.swift
//  ownplayer-app
//
//  Created by it3 on 5/1/26.
//

import SwiftUI

struct EpisodesView: View {
    let show: ShowDetail
    let year: Int
    let month: Int
    @ObservedObject var auth: AuthViewModel
    @EnvironmentObject private var playback: PlaybackController
    @State private var state: LoadState<[ListedEpisode]> = .idle

    var body: some View {
        contentView
            .navigationTitle(monthTitle)
            .task { await load(quietly: true) }
            .refreshable { await load() }
            // The rows show where each episode was left, which these two change.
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
        case .loaded(let episodes) where episodes.isEmpty:
            EmptyStateView(message: "No episodes in this month.")
        case .loaded(let episodes):
            List {
                // Whose month it is: the page may have been reached without
                // the show's own.
                Section {
                    ForEach(episodes) { episode in
                        NavigationLink(value: EpisodeRouteKey(episode: episode.episode, show: show)) {
                            EpisodeRow(
                                episode: episode,
                                isPlayingHere: playback.isPlayingHere(.episode(episode.id))
                            )
                        }
                    }
                } header: {
                    Text(show.name)
                        .textCase(nil)
                }
            }
        }
    }

    private var monthTitle: String {
        "\(monthName(month)) \(year)"
    }

    private func load(quietly: Bool = false) async {
        await loadPage(into: $state, auth: auth, quietly: quietly) { client in
            try await client.listEpisodes(showId: show.id, year: year, month: month).episodes
        }
    }
}

private struct EpisodeRow: View {
    let episode: ListedEpisode
    let isPlayingHere: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(formattedDate(episode.aired_on))
                .font(.body)
            if let title = episode.title {
                Text(title)
                    .font(.subheadline)
                    .lineLimit(1)
            }
            HStack(spacing: 8) {
                let slot = formatTimeSlot(episode.time_slot)
                if !slot.isEmpty {
                    Text(slot)
                        .font(.caption.monospacedDigit())
                        .foregroundStyle(.secondary)
                }
                if let chapters = episode.chapters, !chapters.isEmpty {
                    Text(counted(chapters.count, "chapter"))
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }
            PlayStateView(
                isPlayingHere: isPlayingHere,
                positionMs: episode.position_ms,
                durationMs: episode.duration_ms,
                completed: episode.completed,
                lastPlayedAt: episode.last_played_at
            )
        }
        .rowSeparatorAtLeadingEdge()
    }

    private func formattedDate(_ date: Date) -> String {
        DateFormatter.sharedISODate.string(from: date)
    }
}
