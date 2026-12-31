//
//  StationsView.swift
//  ownplayer-app
//
//  Created by it3 on 5/1/26.
//

import SwiftUI

private enum RailKind {
    case inProgress
    case completed
}

struct StationsView: View {
    @ObservedObject var auth: AuthViewModel
    @EnvironmentObject private var playback: PlaybackController
    @EnvironmentObject private var navigation: NavigationCoordinator
    @State private var state: LoadState<[Station]> = .idle
    @State private var inProgressState: LoadState<[RecentEpisode]> = .idle
    @State private var recentState: LoadState<[RecentEpisode]> = .idle
    @State private var favoritesState: LoadState<[FavoriteShow]> = .idle
    /// The server has a bucket for uploads.
    @State private var hasUploads = false
    @State private var didInitialLoad = false
    @State private var pendingDismissEpisode: RecentEpisode?
    /// The episode to take off Continue listening once the player session,
    /// which that needs, is claimed.
    @State private var claimForEpisode: RecentEpisode?
    @State private var dismissErrorMessage: String?
    @State private var isRefreshing = false
    private static let railRefreshInterval: UInt64 = 15_000_000_000

    var body: some View {
        List {
            railSection("Continue listening", state: inProgressState, kind: .inProgress)

            if case .loaded(let favorites) = favoritesState, !favorites.isEmpty {
                Section("Favorites") {
                    Rail(entries: favorites) { FavoriteCard(entry: $0) }
                }
                .railRow()
            }

            railSection("Recently completed", state: recentState, kind: .completed)

            if hasUploads {
                Section {
                    uploadsRow
                }
            }

            Section("Stations") {
                stationsSectionContent
            }

            Section {
                AppVersionFooter()
            }
            .listRowBackground(Color.clear)
            .listRowSeparator(.hidden)
        }
        .navigationTitle("Home")
        .task {
            guard !didInitialLoad else { return }
            didInitialLoad = true
            await loadAll()
        }
        .task {
            await refreshRailsPeriodically()
        }
        .onAppear {
            if didInitialLoad {
                Task { await loadRails() }
            }
        }
        // NavigationStack does not re-fire .onAppear on the root when the user
        // pops back to it, so an episode completed inside a pushed view would
        // otherwise wait up to railRefreshInterval to show up here. Refresh
        // immediately whenever a completion lands or a new track is started
        // (the latter ticks once per track, not on every 5s progress save).
        .onChange(of: playback.completionTick) { _, _ in
            if didInitialLoad {
                Task { await loadRails() }
            }
        }
        .onChange(of: playback.currentTrackTick) { _, _ in
            if didInitialLoad {
                Task { await loadRails() }
            }
        }
        .refreshable {
            isRefreshing = true
            await loadAll()
            isRefreshing = false
        }
        .toolbar {
            ToolbarItem(placement: .navigation) {
                Button {
                    Task {
                        isRefreshing = true
                        await loadAll()
                        isRefreshing = false
                    }
                } label: {
                    if isRefreshing {
                        ProgressView()
                    } else {
                        Label("Refresh", systemImage: "arrow.clockwise")
                    }
                }
                .disabled(isRefreshing)
            }
        }
        .appToolbar(auth: auth)
        .confirmationDialog(
            "Remove from Continue listening?",
            isPresented: Binding(
                get: { pendingDismissEpisode != nil },
                set: { if !$0 { pendingDismissEpisode = nil } }
            ),
            titleVisibility: .visible,
            presenting: pendingDismissEpisode
        ) { episode in
            Button("Mark as Completed") {
                markInProgressCompleted(episode)
            }
            Button("Delete Progress", role: .destructive) {
                removeInProgress(episode)
            }
            Button("Cancel", role: .cancel) { }
        } message: { episode in
            Text(episode.show_name)
        }
        // Each alert is anchored on its own isolated view rather than stacked
        // directly on the List. Multiple presentation modifiers competing on a
        // single view leaves the boolean-driven alert stuck after its first
        // dismissal, so re-pressing X would set the flag but never re-present
        // until the list refreshed and rebuilt the subtree.
        .background {
            let episode = claimForEpisode
            Color.clear
                .claimSessionAlert(
                    isPresented: Binding(
                        get: { claimForEpisode != nil },
                        set: { if !$0 { claimForEpisode = nil } }
                    ),
                    playback: playback
                ) { isHeld in
                    if isHeld {
                        pendingDismissEpisode = episode
                    } else {
                        dismissErrorMessage = claimFailedMessage
                    }
                }
        }
        .background {
            Color.clear
                .alert(
                    "Couldn't update Continue listening",
                    isPresented: Binding(
                        get: { dismissErrorMessage != nil },
                        set: { if !$0 { dismissErrorMessage = nil } }
                    ),
                    presenting: dismissErrorMessage
                ) { _ in
                    Button("OK", role: .cancel) { }
                } message: { message in
                    Text(message)
                }
        }
        .navigationDestination(for: Station.self) { station in
            ShowsView(station: station.id, auth: auth)
        }
        .navigationDestination(for: ShowDetail.self) { show in
            MonthsView(show: show, auth: auth)
        }
        .navigationDestination(for: MonthRouteKey.self) { key in
            EpisodesView(show: key.show, year: key.year, month: key.month, auth: auth)
        }
        .navigationDestination(for: EpisodeRouteKey.self) { key in
            EpisodeDetailView(route: key, auth: auth)
        }
        .navigationDestination(for: ShowRecentEpisodesRouteKey.self) { key in
            ShowRecentEpisodesView(
                showId: key.showId,
                fallbackName: key.fallbackName,
                isFromMonths: key.isFromMonths,
                auth: auth
            )
        }
        .navigationDestination(for: UploadsRouteKey.self) { _ in
            UploadsView(auth: auth)
        }
    }

    private var uploadsRow: some View {
        Button {
            navigation.path.append(UploadsRouteKey())
        } label: {
            HStack {
                Label("Uploads", systemImage: "tray.full")
                    .font(.body)
                Spacer()
                Image(systemName: "chevron.right")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(.tertiary)
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }

    @ViewBuilder
    private var stationsSectionContent: some View {
        switch state {
        case .idle, .loading:
            HStack {
                Spacer()
                ProgressView()
                Spacer()
            }
        case .failed(let message):
            VStack(alignment: .leading, spacing: 8) {
                Text(message)
                    .foregroundStyle(.secondary)
                    .font(.subheadline)
                Button("Retry") { Task { await loadAll() } }
                    .buttonStyle(.bordered)
            }
        case .loaded(let stations) where stations.isEmpty:
            Text("No stations indexed yet.")
                .foregroundStyle(.secondary)
        case .loaded(let stations):
            ForEach(stations) { station in
                Button {
                    navigation.path.append(station)
                } label: {
                    HStack {
                        Text(station.id)
                            .font(.body)
                        Spacer()
                        CountBadge(count: station.show_count)
                        Image(systemName: "chevron.right")
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(.tertiary)
                    }
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
            }
        }
    }

    /// Left out while there is nothing to show in it.
    @ViewBuilder
    private func railSection(
        _ title: String,
        state: LoadState<[RecentEpisode]>,
        kind: RailKind
    ) -> some View {
        if case .loaded(let entries) = state, entries.isEmpty {
            EmptyView()
        } else {
            Section(title) {
                railSectionContent(state: state, kind: kind)
            }
            .railRow()
        }
    }

    @ViewBuilder
    private func railSectionContent(
        state: LoadState<[RecentEpisode]>,
        kind: RailKind
    ) -> some View {
        switch state {
        case .idle, .loading:
            HStack {
                Spacer()
                ProgressView()
                Spacer()
            }
            .frame(minHeight: 88)
        case .failed(let message):
            VStack(alignment: .leading, spacing: 8) {
                Text(message)
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                Button("Retry") { Task { await loadRails(showLoading: true) } }
                    .buttonStyle(.bordered)
            }
            .padding(.vertical, 8)
        case .loaded(let entries):
            Rail(entries: entries) { entry in
                RecentCard(entry: entry, kind: kind) {
                    if auth.playerSessionToken != nil {
                        pendingDismissEpisode = entry
                    } else {
                        claimForEpisode = entry
                    }
                }
            }
        }
    }

    private func loadAll() async {
        guard let client = APIClient(auth: auth) else {
            state = .failed("Not signed in.")
            inProgressState = .failed("Not signed in.")
            recentState = .failed("Not signed in.")
            favoritesState = .failed("Not signed in.")
            return
        }
        if case .loaded = state {} else { state = .loading }
        if case .loaded = inProgressState {} else { inProgressState = .loading }
        if case .loaded = recentState {} else { recentState = .loading }
        if case .loaded = favoritesState {} else { favoritesState = .loading }
        async let stationsResult = client.listStations()
        async let inProgressResult = client.listInProgress()
        async let recentResult = client.listRecentCompleted()
        async let favoritesResult = client.listFavorites()
        async let statusResult = client.status()

        do {
            let stations = try await stationsResult
            state = .loaded(stations.stations)
        } catch APIError.unauthorized {
            auth.logout()
            return
        } catch {
            state = .failed(errorMessage(error))
        }

        do {
            inProgressState = .loaded(try await inProgressResult.episodes)
        } catch APIError.unauthorized {
            auth.logout()
            return
        } catch {
            inProgressState = .failed(errorMessage(error))
        }

        do {
            recentState = .loaded(try await recentResult.episodes)
        } catch APIError.unauthorized {
            auth.logout()
            return
        } catch {
            recentState = .failed(errorMessage(error))
        }

        do {
            favoritesState = .loaded(try await favoritesResult.favorites)
        } catch APIError.unauthorized {
            auth.logout()
            return
        } catch {
            favoritesState = .failed(errorMessage(error))
        }

        // Only for the way to the uploads: a failure is not worth a word, and
        // what was known before stands.
        do {
            hasUploads = try await statusResult.uploads_enabled
        } catch APIError.unauthorized {
            auth.logout()
        } catch {
        }
    }

    private func loadRails(showLoading: Bool = false) async {
        guard let client = APIClient(auth: auth) else { return }
        if showLoading {
            inProgressState = .loading
            recentState = .loading
            favoritesState = .loading
        }
        async let inProgressResult = client.listInProgress()
        async let recentResult = client.listRecentCompleted()
        async let favoritesResult = client.listFavorites()

        do {
            inProgressState = .loaded(try await inProgressResult.episodes)
        } catch APIError.unauthorized {
            auth.logout()
            return
        } catch {
            // User-initiated retry surfaces the error so the rail can show another Retry button;
            // background refreshes keep prior loaded values rather than overwriting them.
            if showLoading {
                inProgressState = .failed(errorMessage(error))
            }
        }

        do {
            recentState = .loaded(try await recentResult.episodes)
        } catch APIError.unauthorized {
            auth.logout()
            return
        } catch {
            if showLoading {
                recentState = .failed(errorMessage(error))
            }
        }

        do {
            favoritesState = .loaded(try await favoritesResult.favorites)
        } catch APIError.unauthorized {
            auth.logout()
            return
        } catch {
            if showLoading {
                favoritesState = .failed(errorMessage(error))
            }
        }
    }

    private func refreshRailsPeriodically() async {
        while !Task.isCancelled {
            try? await Task.sleep(nanoseconds: Self.railRefreshInterval)
            if Task.isCancelled { return }
            await loadRails()
        }
    }

    private func markInProgressCompleted(_ episode: RecentEpisode) {
        guard case .loaded(let episodes) = inProgressState else { return }
        guard episodes.contains(where: { $0.id == episode.id }) else { return }

        Task { [episode] in
            let succeeded = await playback.markEpisodeCompleted(
                episodeId: episode.id,
                positionMs: episode.position_ms,
                durationMs: episode.duration_ms
            )
            guard succeeded else {
                dismissErrorMessage = "Failed to mark as completed. Please try again."
                return
            }
            if case .loaded(let current) = inProgressState {
                inProgressState = .loaded(current.filter { $0.id != episode.id })
            }
        }
    }

    private func removeInProgress(_ episode: RecentEpisode) {
        guard case .loaded(let episodes) = inProgressState else { return }
        guard episodes.contains(where: { $0.id == episode.id }) else { return }
        guard let playerToken = auth.playerSessionToken else {
            claimForEpisode = episode
            return
        }

        Task { [episode, playerToken] in
            guard let client = APIClient(auth: auth) else { return }
            do {
                try await playback.deleteProgress(
                    episodeId: episode.id,
                    client: client,
                    playerToken: playerToken
                )
                if case .loaded(let current) = inProgressState {
                    inProgressState = .loaded(current.filter { $0.id != episode.id })
                }
            } catch APIError.unauthorized {
                auth.logout()
            } catch {
                dismissErrorMessage = "Failed to remove from Continue listening. \(errorMessage(error))"
            }
        }
    }
}

/// A row of cards that scrolls sideways. The cards are all as tall as the
/// tallest, whatever the text size.
private struct Rail<Entry: Identifiable, Card: View>: View {
    let entries: [Entry]
    @ViewBuilder let card: (Entry) -> Card

    var body: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 12) {
                ForEach(entries) { entry in
                    card(entry)
                }
            }
            .fixedSize(horizontal: false, vertical: true)
        }
    }
}

private extension View {
    /// The look of a rail's row in the list: the cards alone, on its background.
    func railRow() -> some View {
        listRowInsets(EdgeInsets())
            .listRowBackground(Color.clear)
            .listRowSeparator(.hidden)
    }

    func railCard() -> some View {
        padding(14)
            .frame(width: 240, alignment: .topLeading)
            .frame(minHeight: 112, maxHeight: .infinity, alignment: .topLeading)
            .background(
                Color(.secondarySystemGroupedBackground),
                in: RoundedRectangle(cornerRadius: 16)
            )
    }
}

private struct FavoriteCard: View {
    let entry: FavoriteShow
    @EnvironmentObject var navigation: NavigationCoordinator

    var body: some View {
        Button {
            navigation.path.append(
                ShowRecentEpisodesRouteKey(showId: entry.id, fallbackName: entry.name)
            )
        } label: {
            content
        }
        .buttonStyle(.plain)
    }

    private var content: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(entry.station.uppercased())
                .font(.caption2.weight(.semibold))
                .foregroundStyle(.secondary)
                .lineLimit(1)
            Text(entry.name)
                .font(.headline)
                .foregroundStyle(.primary)
                .lineLimit(2)
                .multilineTextAlignment(.leading)
            Text("\(entry.episode_count) \(entry.episode_count == 1 ? "episode" : "episodes")")
                .font(.caption.monospacedDigit())
                .foregroundStyle(.secondary)
            Spacer(minLength: 0)
            if let latest = entry.latest_aired_on {
                Text("Latest: \(DateFormatter.sharedISODate.string(from: latest))")
                    .font(.caption.monospacedDigit())
                    .foregroundStyle(.secondary)
            }
        }
        .railCard()
    }
}

private struct RecentCard: View {
    let entry: RecentEpisode
    let kind: RailKind
    /// Asked for from an episode in progress alone.
    let onRemove: () -> Void
    @EnvironmentObject var playback: PlaybackController
    @EnvironmentObject var navigation: NavigationCoordinator

    var body: some View {
        Button {
            let synthesized = entry.synthesizedEpisodeAndShow()
            // Push month then episode so the back button leads to the show's
            // month view (matching the drill-through path Stations → Shows →
            // Months → Episodes → EpisodeDetail).
            let calendar = Calendar(identifier: .gregorian)
            let components = calendar.dateComponents([.year, .month], from: entry.aired_on)
            if let year = components.year, let month = components.month {
                navigation.path.append(
                    MonthRouteKey(show: synthesized.show, year: year, month: month)
                )
            }
            navigation.path.append(
                EpisodeRouteKey(episode: synthesized.episode, show: synthesized.show)
            )
        } label: {
            content
        }
        .buttonStyle(.plain)
        .overlay(alignment: .topTrailing) {
            if kind == .inProgress {
                removeButton
            }
        }
        .overlay(alignment: .bottomTrailing) {
            if kind == .inProgress, !isNowPlaying {
                playButton
            }
        }
    }

    /// Plays on from where the episode was left, without its page first.
    private var playButton: some View {
        Button {
            let synthesized = entry.synthesizedEpisodeAndShow()
            playback.play(.episode(synthesized.episode, show: synthesized.show))
        } label: {
            Image(systemName: "play.circle.fill")
                .font(.system(size: 34))
                .symbolRenderingMode(.hierarchical)
                .foregroundStyle(.tint)
                .frame(width: 44, height: 44)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .padding(6)
        .accessibilityLabel("Resume \(entry.show_name)")
    }

    private var content: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(entry.show_name)
                .font(.headline)
                .foregroundStyle(.primary)
                .lineLimit(2)
                .multilineTextAlignment(.leading)
                // Clear of the button in the corner.
                .padding(.trailing, kind == .inProgress ? 24 : 0)
            if let title = entry.title {
                Text(title)
                    .font(.subheadline)
                    .foregroundStyle(.primary)
                    .lineLimit(1)
            }
            HStack(spacing: 6) {
                Text(DateFormatter.sharedISODate.string(from: entry.aired_on))
                let slot = formatTimeSlot(entry.time_slot)
                if !slot.isEmpty {
                    Text("·")
                    Text(slot)
                }
            }
            .lineLimit(1)
            .minimumScaleFactor(0.6)
            .font(.caption.monospacedDigit())
            .foregroundStyle(.secondary)
            Spacer(minLength: 0)
            footer
        }
        .railCard()
    }

    @ViewBuilder
    private var footer: some View {
        if isNowPlaying {
            Label("Now Playing", systemImage: "waveform")
                .font(.caption.weight(.semibold))
                .foregroundStyle(.tint)
                .padding(.horizontal, 8)
                .padding(.vertical, 4)
                .background(Color.accentColor.opacity(0.15), in: Capsule())
        } else if kind == .inProgress {
            if let durationMs = entry.duration_ms, durationMs > 0 {
                VStack(alignment: .leading, spacing: 4) {
                    ProgressView(
                        value: Double(min(entry.position_ms, durationMs)),
                        total: Double(durationMs)
                    )
                    .progressViewStyle(.linear)
                    Text("\(formatMs(entry.position_ms)) / \(formatMs(durationMs))")
                        .font(.caption2.monospacedDigit())
                        .foregroundStyle(.secondary)
                }
                // Clear of the play button.
                .padding(.trailing, 44)
            }
        } else {
            CompletedLabel(lastPlayedAt: entry.last_played_at)
        }
    }

    private var removeButton: some View {
        Button(action: onRemove) {
            Image(systemName: "xmark")
                .font(.caption.weight(.semibold))
                .foregroundStyle(.secondary)
                .frame(width: 22, height: 22)
                .background(Color.secondary.opacity(0.15), in: Circle())
                .frame(width: 44, height: 44)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel("Dismiss \(entry.show_name) from Continue listening")
        .accessibilityHint("Shows options to mark as completed or delete progress")
    }

    private var isNowPlaying: Bool {
        playback.currentTrackID == .episode(entry.id)
            && playback.sessionState == .active
            && !playback.needsResumeFromSnapshot
    }
}

extension RecentEpisode {
    func synthesizedEpisodeAndShow() -> (episode: Episode, show: ShowDetail) {
        // PlaybackController only reads episode.id / aired_on / time_slot / title and show.name,
        // so the unset fields below are safe placeholders for the rail-driven entry path.
        let show = ShowDetail(
            id: show_id,
            station: station,
            name: show_name,
            episode_count: 0
        )
        let episode = Episode(
            id: id,
            aired_on: aired_on,
            time_slot: time_slot,
            title: title,
            s3_key: "",
            chapters: nil
        )
        return (episode, show)
    }
}
