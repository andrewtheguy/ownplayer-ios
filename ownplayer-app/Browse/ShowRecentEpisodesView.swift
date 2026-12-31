//
//  ShowRecentEpisodesView.swift
//  ownplayer-app
//
//  Created by it3 on 5/1/26.
//

import SwiftUI

struct ShowRecentEpisodesView: View {
    let showId: Int
    let fallbackName: String
    let isFromMonths: Bool
    @ObservedObject var auth: AuthViewModel
    @EnvironmentObject var playback: PlaybackController
    @State private var state: LoadState<RecentShowEpisodesResponse> = .idle
    @State private var didInitialLoad = false

    var body: some View {
        contentView
            .navigationTitle(loadedShowName ?? fallbackName)
            .navigationBarTitleDisplayMode(.inline)
            .task {
                await load(quietly: true)
                didInitialLoad = true
            }
            .refreshable { await load() }
            // Episode rows show position / completed status from the catalog
            // response. When a completion lands (either via the now-playing
            // sheet, the detail-view button, or a queued flush) the rail
            // refreshes immediately instead of waiting for a manual reload.
            // Gated on didInitialLoad so a completionTick bump mid-navigation
            // can't race the .task's initial load.
            .onChange(of: playback.completionTick) { _, _ in
                guard didInitialLoad else { return }
                Task { await load(quietly: true) }
            }
            .appToolbar(auth: auth)
    }

    private var loadedShowName: String? {
        if case .loaded(let response) = state { return response.show.name }
        return nil
    }

    @ViewBuilder
    private var contentView: some View {
        switch state {
        case .idle, .loading:
            ProgressView().controlSize(.large)
        case .failed(let message):
            ErrorStateView(message: message) { Task { await load() } }
        case .loaded(let response) where response.episodes.isEmpty:
            EmptyStateView(message: "No episodes for this show yet.")
        case .loaded(let response):
            List {
                Section {
                    ForEach(response.episodes) { episode in
                        NavigationLink(value: routeKey(for: episode, show: response.show)) {
                            ShowEpisodeRow(
                                episode: episode,
                                isPlayingHere: playback.isPlayingHere(.episode(episode.id))
                            )
                        }
                    }
                }
                if !isFromMonths {
                    // Only the latest are above.
                    Section {
                        NavigationLink(value: response.show) {
                            HStack {
                                Label("All episodes by month", systemImage: "calendar")
                                Spacer()
                                CountText(count: response.show.episode_count, noun: "episode")
                            }
                        }
                    }
                }
            }
        }
    }

    private func routeKey(for episode: ShowEpisode, show: ShowDetail) -> EpisodeRouteKey {
        // ShowEpisode lacks s3_key/chapters; EpisodeDetailView refetches via
        // getEpisodeDetail and shows the placeholder Episode only during the
        // initial loading window. Same pattern as RecentEpisode.synthesizedEpisodeAndShow.
        let synthesizedEpisode = Episode(
            id: episode.id,
            aired_on: episode.aired_on,
            time_slot: episode.time_slot,
            title: episode.title,
            s3_key: "",
            chapters: nil
        )
        return EpisodeRouteKey(episode: synthesizedEpisode, show: show)
    }

    private func load(quietly: Bool = false) async {
        await loadPage(into: $state, auth: auth, quietly: quietly) { client in
            try await client.listRecentShowEpisodes(showId: showId)
        }
    }
}

private struct ShowEpisodeRow: View {
    let episode: ShowEpisode
    let isPlayingHere: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 8) {
                Text(DateFormatter.sharedISODate.string(from: episode.aired_on))
                    .font(.body)
                let slot = formatTimeSlot(episode.time_slot)
                if !slot.isEmpty {
                    Text(slot)
                        .font(.caption.monospacedDigit())
                        .foregroundStyle(.secondary)
                }
            }
            if let title = episode.title {
                Text(title)
                    .font(.subheadline)
                    .lineLimit(1)
            }
            PlayStateView(
                isPlayingHere: isPlayingHere,
                positionMs: episode.position_ms,
                durationMs: episode.duration_ms,
                completed: episode.completed,
                lastPlayedAt: episode.last_played_at
            )
        }
        .padding(.vertical, 2)
        .rowSeparatorAtLeadingEdge()
    }
}
