//
//  EpisodeDetailView.swift
//  ownplayer-app
//
//  Created by it3 on 5/1/26.
//

import SwiftUI

struct EpisodeDetailView: View {
    let route: EpisodeRouteKey
    @ObservedObject var auth: AuthViewModel
    @EnvironmentObject var playback: PlaybackController
    @State private var state: LoadState<EpisodeDetail> = .idle
    @State private var savedProgress: ProgressResponse?
    @State private var summariesState: LoadState<[ChapterSummary]> = .idle
    @State private var expandedSummaries: Set<Int> = []
    @State private var markCompletedInFlight = false
    @State private var markCompletedError: String?
    @State private var claimToMarkCompleted = false
    private static let progressRefreshInterval: UInt64 = 15_000_000_000

    var body: some View {
        List {
            summarySection
            detailsSections
            chapterSummariesSection
        }
        .navigationTitle("Episode")
        .navigationBarTitleDisplayMode(.inline)
        .appToolbar(auth: auth)
        .task(id: route.episode.id) {
            await load()
            await refreshProgressPeriodically()
        }
        .refreshable { await load() }
        .onChange(of: playback.completionTick) { _, _ in
            Task { await refreshProgress() }
        }
        .onChange(of: playback.currentTrackTick) { _, _ in
            Task { await refreshProgress() }
        }
    }

    private var displayedEpisode: Episode {
        switch state {
        case .loaded(let detail):
            return detail.episode
        default:
            return route.episode
        }
    }

    private var displayedShow: ShowDetail {
        switch state {
        case .loaded(let detail):
            return detail.show
        default:
            return route.show
        }
    }

    private var summarySection: some View {
        Section {
            VStack(alignment: .leading, spacing: 14) {
                VStack(alignment: .leading, spacing: 4) {
                    Text(displayedShow.name)
                        .font(.title2.weight(.bold))
                        .lineLimit(2)

                    if let title = displayedEpisode.title {
                        Text(title)
                            .font(.headline)
                            .fixedSize(horizontal: false, vertical: true)
                    }

                    Text(DateFormatter.sharedISODate.string(from: displayedEpisode.aired_on))
                        .font(.subheadline.weight(.medium))
                        .foregroundStyle(.secondary)
                }

                HStack(spacing: 6) {
                    Image(systemName: "antenna.radiowaves.left.and.right")
                    Text(displayedShow.station)
                    let slot = formatTimeSlot(displayedEpisode.time_slot)
                    if !slot.isEmpty {
                        Text("·")
                        Text(slot)
                    }
                    if isCurrent, let format = playback.currentAudioFormat, !format.isEmpty {
                        Text("·")
                        Text(format.uppercased())
                            .accessibilityLabel("Audio format \(format.uppercased())")
                    }
                }
                .font(.footnote)
                .foregroundStyle(.secondary)

                EpisodePlayButton(
                    controller: playback,
                    track: .episode(displayedEpisode, show: displayedShow),
                    savedProgress: savedProgress
                )

                if let savedProgress, savedProgress.completed {
                    CompletedLabel(lastPlayedAt: savedProgress.last_played_at)
                } else {
                    if !isCurrent, let savedPositionText {
                        Label(savedPositionText, systemImage: "clock.arrow.circlepath")
                            .font(.footnote.monospacedDigit())
                            .foregroundStyle(.secondary)
                    }
                    markCompletedButton
                }

                if let markCompletedError {
                    Label(markCompletedError, systemImage: "exclamationmark.triangle")
                        .font(.footnote)
                        .foregroundStyle(.red)
                }
            }
            .padding(.vertical, 8)
        }
    }

    private var markCompletedButton: some View {
        Button {
            // Playing since an offline start, without a token, this device can
            // complete only the episode it plays.
            if playback.sessionState == .active, isCurrent || auth.playerSessionToken != nil {
                Task { await markCompleted() }
            } else {
                claimToMarkCompleted = true
            }
        } label: {
            HStack(spacing: 8) {
                if markCompletedInFlight {
                    ProgressView()
                        .controlSize(.small)
                } else {
                    Image(systemName: "checkmark.circle")
                }
                Text("Mark as completed")
            }
            .font(.footnote)
            .frame(maxWidth: .infinity, alignment: .center)
            .padding(.vertical, 4)
        }
        .buttonStyle(.bordered)
        .controlSize(.regular)
        .disabled(markCompletedInFlight || playback.sessionState == .activating)
        .accessibilityLabel("Mark this episode as completed")
        .claimSessionAlert(isPresented: $claimToMarkCompleted, playback: playback) { isHeld in
            if isHeld {
                Task { await markCompleted() }
            } else {
                markCompletedError = claimFailedMessage
            }
        }
    }

    private func markCompleted() async {
        guard !markCompletedInFlight else { return }
        markCompletedInFlight = true
        markCompletedError = nil
        let episodeId = displayedEpisode.id
        let positionMs = savedProgress?.position_ms ?? 0
        let durationMs = savedProgress?.duration_ms
        let succeeded = await playback.markEpisodeCompleted(
            episodeId: episodeId,
            positionMs: positionMs,
            durationMs: durationMs
        )
        markCompletedInFlight = false
        if succeeded {
            await refreshProgress()
        } else {
            markCompletedError = "Couldn't mark this episode complete. Try again."
        }
    }

    private var isCurrent: Bool {
        playback.currentTrackID == .episode(displayedEpisode.id)
    }

    private var savedPositionText: String? {
        guard let savedProgress, !savedProgress.completed, savedProgress.position_ms > 0 else {
            return nil
        }

        if let durationMs = savedProgress.duration_ms, durationMs > 0 {
            return "Saved position \(formatMs(savedProgress.position_ms)) / \(formatMs(durationMs))"
        }

        return "Saved position \(formatMs(savedProgress.position_ms))"
    }

    @ViewBuilder
    private var detailsSections: some View {
        switch state {
        case .idle, .loading:
            Section("Details") {
                HStack(spacing: 12) {
                    ProgressView()
                    Text("Loading episode details…")
                        .foregroundStyle(.secondary)
                }
            }
        case .failed(let message):
            Section("Details") {
                VStack(alignment: .leading, spacing: 12) {
                    Text(message)
                        .foregroundStyle(.secondary)
                    Button("Retry") { Task { await load() } }
                        .buttonStyle(.bordered)
                }
                .padding(.vertical, 4)
            }
        case .loaded(let detail):
            Section("Chapters") {
                if let chapters = detail.chapters, !chapters.isEmpty {
                    ForEach(chapters, id: \.self) { chapter in
                        chapterRow(chapter)
                    }
                } else {
                    Text("No chapter info available for this episode.")
                        .foregroundStyle(.secondary)
                }
            }
        }
    }

    private func chapterRow(_ chapter: Chapter) -> some View {
        Button {
            playback.playChapter(chapter, of: .episode(displayedEpisode, show: displayedShow))
        } label: {
            HStack(spacing: 12) {
                VStack(alignment: .leading, spacing: 4) {
                    if !chapter.title.isEmpty {
                        Text(chapter.title)
                            .font(.body)
                    }
                    Text("\(formatMs(chapter.start)) - \(formatMs(chapter.end))")
                        .font(.caption.monospacedDigit())
                        .foregroundStyle(.secondary)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                Image(systemName: "play.fill")
                    .font(.footnote)
                    .foregroundStyle(.tint)
                    .accessibilityHidden(true)
            }
            .padding(.vertical, 2)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityHint("Plays from this chapter")
    }

    @ViewBuilder
    private var chapterSummariesSection: some View {
        switch summariesState {
        case .idle, .loading:
            Section("Chapter summaries") {
                HStack(spacing: 12) {
                    ProgressView()
                    Text("Loading chapter summaries…")
                        .foregroundStyle(.secondary)
                }
            }
        case .failed(let message):
            Section("Chapter summaries") {
                VStack(alignment: .leading, spacing: 12) {
                    Text(message)
                        .foregroundStyle(.secondary)
                    Button("Retry") { Task { await loadSummaries() } }
                        .buttonStyle(.bordered)
                }
                .padding(.vertical, 4)
            }
        case .loaded(let summaries) where summaries.isEmpty:
            EmptyView()
        case .loaded(let summaries):
            Section {
                ForEach(summaries) { summary in
                    chapterSummaryRow(summary)
                }
            } header: {
                HStack {
                    Text("Chapter summaries")
                    Spacer()
                    Text("\(summaries.count)")
                        .foregroundStyle(.secondary)
                        .font(.caption.monospacedDigit())
                }
            }
        }
    }

    private func chapterSummaryRow(_ summary: ChapterSummary) -> some View {
        let isOpen = expandedSummaries.contains(summary.index)
        return VStack(alignment: .leading, spacing: 8) {
            Button {
                if isOpen { expandedSummaries.remove(summary.index) }
                else { expandedSummaries.insert(summary.index) }
            } label: {
                HStack {
                    Text(String(format: "Chapter %02d", summary.index))
                        .font(.subheadline.weight(.medium))
                    Spacer()
                    Image(systemName: isOpen ? "chevron.down" : "chevron.right")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(.secondary)
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityHint(isOpen ? "Collapse summary" : "Expand summary")

            if isOpen {
                Text(summary.content)
                    .font(.body)
                    .foregroundStyle(.primary)
                    .textSelection(.enabled)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .padding(.vertical, 4)
    }

    private func load() async {
        guard let client = APIClient(auth: auth) else {
            state = .failed("Not signed in.")
            return
        }

        // What is on screen stays while it is asked for again.
        if case .loaded = state {} else { state = .loading }
        do {
            async let detailRequest = client.getEpisodeDetail(episodeId: route.episode.id)
            async let progressRequest = client.getProgress(track: .episode(route.episode.id))

            state = .loaded(try await detailRequest)

            do {
                savedProgress = try await progressRequest
            } catch APIError.unauthorized {
                auth.logout()
            } catch {
                // Transient: keep existing savedProgress.
            }
        } catch APIError.unauthorized {
            auth.logout()
        } catch {
            // Cancelled with the page, or by a pull that was let go.
            if Task.isCancelled { return }
            // Offline, what was loaded is still what there is to show.
            if case .loaded = state {} else { state = .failed(errorMessage(error)) }
        }

        await loadSummaries()
    }

    private func loadSummaries() async {
        guard let client = APIClient(auth: auth) else {
            summariesState = .failed("Not signed in.")
            return
        }
        if case .loaded = summariesState {} else { summariesState = .loading }
        do {
            let response = try await client.getChapterSummaries(episodeId: route.episode.id)
            summariesState = .loaded(response.summaries)
        } catch APIError.unauthorized {
            auth.logout()
        } catch APIError.notFound {
            summariesState = .loaded([])
        } catch {
            if Task.isCancelled { return }
            summariesState = .failed(errorMessage(error))
        }
    }

    private func refreshProgressPeriodically() async {
        while !Task.isCancelled {
            try? await Task.sleep(nanoseconds: Self.progressRefreshInterval)
            if Task.isCancelled { return }
            await refreshProgress()
        }
    }

    private func refreshProgress() async {
        guard let client = APIClient(auth: auth) else { return }
        do {
            // Background tick: keep prior savedProgress on transient errors so the
            // UI doesn't flicker between a known state and "not loaded yet".
            savedProgress = try await client.getProgress(track: .episode(route.episode.id))
        } catch APIError.unauthorized {
            auth.logout()
        } catch {
            // Transient: keep existing savedProgress.
        }
    }
}

/// The episode's main button: it plays the episode, or pauses and resumes it
/// once it is the one in the player. A view of its own because it follows the
/// player, which changes twice a second.
private struct EpisodePlayButton: View {
    @ObservedObject var controller: PlaybackController
    @ObservedObject var player: AudioPlayerViewModel
    let track: Track
    let savedProgress: ProgressResponse?

    init(controller: PlaybackController, track: Track, savedProgress: ProgressResponse?) {
        self.controller = controller
        self.player = controller.player
        self.track = track
        self.savedProgress = savedProgress
    }

    var body: some View {
        Button(action: act) {
            HStack(spacing: 8) {
                if isStarting {
                    ProgressView()
                } else {
                    Image(systemName: isPlaying ? "pause.fill" : "play.fill")
                }
                Text(title)
            }
            .font(.headline)
            .frame(maxWidth: .infinity, alignment: .center)
            .padding(.vertical, 4)
        }
        .buttonStyle(.borderedProminent)
        .controlSize(.large)
        .disabled(isStarting || (isLoadedHere && player.playbackUnsupported))
    }

    private var isCurrent: Bool { controller.currentTrackID == track.id }

    /// It is in the player, which this device may use.
    private var isLoadedHere: Bool {
        isCurrent && controller.sessionState == .active && player.hasLoadedAudio
    }

    private var isPlaying: Bool { isLoadedHere && player.isPlaying }

    private var isStarting: Bool {
        isCurrent && (
            controller.phase.isBusy
                || controller.isOpeningToPlay
                || controller.isConfirmingSession
                || controller.sessionState == .activating
        )
    }

    private var isCompleted: Bool {
        isLoadedHere ? controller.replayConfirmNeeded : savedProgress?.completed == true
    }

    private var title: String {
        if isStarting { return "Loading…" }
        if isPlaying { return "Pause" }
        if isCompleted { return "Play Again" }
        if isLoadedHere || (savedProgress?.position_ms ?? 0) > 0 { return "Resume" }
        return "Play Episode"
    }

    private func act() {
        if isCompleted {
            // The button says so: it is not asked again.
            if isLoadedHere {
                controller.confirmReplay()
            } else {
                controller.play(track, from: 0)
            }
        } else if isLoadedHere {
            controller.togglePlayback()
        } else {
            controller.play(track)
        }
    }
}
