//
//  NowPlayingSheet.swift
//  ownplayer-app
//
//  Created by it3 on 5/1/26.
//

import SwiftUI

struct NowPlayingSheet: View {
    @ObservedObject var controller: PlaybackController
    @ObservedObject var player: AudioPlayerViewModel
    @EnvironmentObject var navigation: NavigationCoordinator
    @Environment(\.dismiss) private var dismiss
    @State private var scrubberProgress: Double = 0
    @State private var isScrubbing = false
    @State private var chapterSummaries: [ChapterSummary] = []
    @State private var expandedSummaries: Set<Int> = []
    // The scrubber covers one chapter at a time when the episode has chapters,
    // as on the website; "Show full timeline" switches it to the whole episode.
    @State private var seekMode: SeekMode = .chapter
    /// Chapter the scrubber shows after the user steps away from the one being
    /// played. nil follows playback.
    @State private var browsedChapterIndex: Int?
    @State private var chapterScrubSeconds: Double = 0

    private enum SeekMode {
        case chapter
        case timeline
    }

    init(controller: PlaybackController) {
        self.controller = controller
        self.player = controller.player
    }

    // Drive the chapters list off the controller's cached chapters so the sheet
    // renders chapters offline (hydrated from the snapshot at launch). The
    // server-fetched value is pushed back into the controller's cache.
    private var chapters: [Chapter] { controller.cachedChapters }

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 24) {
                    if let track = controller.currentTrack {
                        metadata(track)
                        detailsLink(track)
                    }
                    playbackControls
                    if player.playbackUnsupported {
                        unplayableBanner
                    } else if controller.replayConfirmNeeded {
                        replayConfirmBanner
                    }
                    if controller.sessionState == .active,
                       !controller.replayConfirmNeeded,
                       !player.playbackUnsupported {
                        progressView
                        if !chapters.isEmpty {
                            chaptersSection
                        }
                        if !chapterSummaries.isEmpty {
                            chapterSummariesSection
                        }
                    }
                    statusView
                }
                .frame(maxWidth: 720, alignment: .leading)
                .padding(24)
            }
            .navigationTitle("Now Playing")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button {
                        dismiss()
                    } label: {
                        Text("Done")
                            .font(.body.weight(.semibold))
                    }
                    .accessibilityLabel("Collapse player")
                }
            }
            .background(groupedBackground)
            .onChange(of: player.progress) { _, newProgress in
                guard !isScrubbing else { return }
                scrubberProgress = newProgress
            }
            .onChange(of: chapterRestingSeconds) { _, newSeconds in
                guard !isScrubbing else { return }
                chapterScrubSeconds = newSeconds
            }
            .onChange(of: followedChapterIndex) { _, followed in
                // Playback reached the chapter the user stepped to: follow it
                // from here on.
                if browsedChapterIndex == followed {
                    browsedChapterIndex = nil
                }
            }
            .onChange(of: controller.currentTrackID) { _, _ in
                browsedChapterIndex = nil
            }
            .onAppear {
                scrubberProgress = displayProgressFraction
                chapterScrubSeconds = chapterRestingSeconds
            }
            .task(id: controller.currentTrackID) {
                await loadChapters(for: controller.currentTrackID)
                await loadChapterSummaries(for: controller.currentTrackID)
            }
            .onChange(of: controller.sessionState) { _, newState in
                // Refetch chapters when the session is (re)claimed so any
                // server-side edits land at the same moment we sync position.
                guard newState == .active else { return }
                Task {
                    await loadChapters(for: controller.currentTrackID)
                    await loadChapterSummaries(for: controller.currentTrackID)
                }
            }
        }
    }

    private func loadChapters(for track: TrackID?) async {
        // An upload has neither chapters nor their summaries.
        guard case .episode(let episodeId) = track else {
            controller.updateCachedChapters([])
            return
        }
        guard let client = APIClient(auth: controller.auth) else { return }
        do {
            let detail = try await client.getEpisodeDetail(episodeId: episodeId)
            // Another track was opened meanwhile: the answer is not about it.
            guard controller.currentTrackID == track else { return }
            controller.updateCachedChapters(detail.chapters ?? [])
        } catch APIError.unauthorized {
            controller.auth.logout()
        } catch {
            // Transport / other failures: keep the cached chapters in place so
            // the offline sheet still renders the last-known list.
        }
    }

    private func loadChapterSummaries(for track: TrackID?) async {
        guard case .episode(let episodeId) = track else {
            chapterSummaries = []
            expandedSummaries = []
            return
        }
        guard let client = APIClient(auth: controller.auth) else { return }
        do {
            let response = try await client.getChapterSummaries(episodeId: episodeId)
            guard controller.currentTrackID == track else { return }
            chapterSummaries = response.summaries
            expandedSummaries.formIntersection(response.summaries.map(\.index))
        } catch APIError.unauthorized {
            controller.auth.logout()
        } catch {
            // Transient failures keep the prior list visible so the sheet still
            // renders summaries when offline after a successful first fetch.
        }
    }

    private var chaptersSection: some View {
        VStack(spacing: 0) {
            ForEach(Array(chapters.enumerated()), id: \.offset) { index, chapter in
                chapterRow(chapter, index: index)
                if index < chapters.count - 1 {
                    Divider()
                }
            }
        }
        .background {
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .fill(.background.secondary)
        }
        // The played part of a row reaches into the corners.
        .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
        .overlay {
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .strokeBorder(Color.primary.opacity(0.08), lineWidth: 1)
        }
    }

    private var chapterSummariesSection: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Text("Chapter summaries")
                    .font(.subheadline.weight(.semibold))
                Spacer()
                Text("\(chapterSummaries.count)")
                    .font(.caption.monospacedDigit())
                    .foregroundStyle(.secondary)
            }
            VStack(spacing: 0) {
                ForEach(Array(chapterSummaries.enumerated()), id: \.element.index) { offset, summary in
                    chapterSummaryRow(summary)
                    if offset < chapterSummaries.count - 1 {
                        Divider()
                    }
                }
            }
            .background {
                RoundedRectangle(cornerRadius: 12, style: .continuous)
                    .fill(.background.secondary)
            }
            .overlay {
                RoundedRectangle(cornerRadius: 12, style: .continuous)
                    .strokeBorder(Color.primary.opacity(0.08), lineWidth: 1)
            }
        }
    }

    private func chapterSummaryRow(_ summary: ChapterSummary) -> some View {
        let isOpen = expandedSummaries.contains(summary.index)
        return VStack(alignment: .leading, spacing: 0) {
            Button {
                if isOpen { expandedSummaries.remove(summary.index) }
                else { expandedSummaries.insert(summary.index) }
            } label: {
                HStack(spacing: 12) {
                    Text(String(format: "Chapter %02d", summary.index))
                        .font(.subheadline.weight(.medium))
                        .frame(maxWidth: .infinity, alignment: .leading)
                    Image(systemName: isOpen ? "chevron.down" : "chevron.right")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(.secondary)
                }
                .padding(.horizontal, 12)
                .padding(.vertical, 10)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityHint(isOpen ? "Collapse summary" : "Expand summary")

            if isOpen {
                Text(summary.content)
                    .font(.subheadline)
                    .foregroundStyle(.primary)
                    .textSelection(.enabled)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(.horizontal, 12)
                    .padding(.bottom, 12)
            }
        }
    }

    private func chapterRow(_ chapter: Chapter, index: Int) -> some View {
        let elapsedMs = self.elapsedMs
        let isCurrent = playheadIsIn(chapter)
        let chapterDurationMs = max(1, chapter.end - chapter.start)
        let chapterProgress = isCurrent
            ? min(1, max(0, Double(elapsedMs - chapter.start) / Double(chapterDurationMs)))
            : 0
        let rightLabel = isCurrent
            ? "-\(formatMs(max(0, chapter.end - elapsedMs)))"
            : formatMs(chapter.end - chapter.start)

        return Button {
            if !player.hasLoadedAudio, let track = controller.currentTrack {
                // Right after launch: there is nothing to seek in yet.
                controller.playChapter(chapter, of: track)
                return
            }
            guard !isCurrent else { return }
            controller.seek(toMilliseconds: chapter.start)
            if player.hasDuration {
                browse(to: index)
            }
        } label: {
            HStack(spacing: 12) {
                Text(chapter.title.isEmpty ? formatMs(chapter.start) : chapter.title)
                    .font(.subheadline.weight(isCurrent ? .semibold : .regular))
                    .lineLimit(1)
                    .truncationMode(.tail)
                    .frame(maxWidth: .infinity, alignment: .leading)
                Text(rightLabel)
                    .font(.caption.monospacedDigit())
                    .foregroundStyle(isCurrent ? .primary : .secondary)
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 10)
            .background {
                if isCurrent {
                    GeometryReader { geo in
                        ZStack(alignment: .leading) {
                            Color.accentColor.opacity(0.15)
                            Color.accentColor.opacity(0.4)
                                .frame(width: geo.size.width * chapterProgress)
                        }
                    }
                }
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }

    private func metadata(_ track: Track) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(track.name)
                .font(.title2.bold())
            if case .episode(let episode, _) = track, let title = episode.title {
                Text(title)
                    .font(.headline)
                    .fixedSize(horizontal: false, vertical: true)
            }
            HStack(spacing: 8) {
                switch track {
                case .episode(let episode, _):
                    Text(DateFormatter.sharedISODate.string(from: episode.aired_on))
                    let slot = formatTimeSlot(episode.time_slot)
                    if !slot.isEmpty {
                        Text("·")
                            .foregroundStyle(.secondary)
                        Text(slot)
                    }
                case .upload(let upload):
                    Text(upload.uploadedText)
                }
                if let format = controller.currentAudioFormat, !format.isEmpty {
                    Text("·")
                        .foregroundStyle(.secondary)
                    Text(format.uppercased())
                        .font(.caption.weight(.semibold))
                        .padding(.horizontal, 6)
                        .padding(.vertical, 2)
                        .background {
                            RoundedRectangle(cornerRadius: 4, style: .continuous)
                                .fill(.secondary.opacity(0.15))
                        }
                        .accessibilityLabel("Audio format \(format.uppercased())")
                }
            }
            .font(.subheadline)
            .foregroundStyle(.secondary)
        }
    }

    private func detailsLink(_ track: Track) -> some View {
        Button {
            openDetails(of: track)
        } label: {
            HStack(spacing: 4) {
                Image(systemName: "list.bullet.rectangle")
                switch track {
                case .episode: Text("Show Episode Details")
                case .upload: Text("Show Uploads")
                }
                Image(systemName: "chevron.right")
                    .font(.caption.weight(.semibold))
            }
            .font(.subheadline.weight(.medium))
        }
        .buttonStyle(.plain)
        .foregroundStyle(.tint)
        .accessibilityHint(detailsHint(track))
    }

    private func detailsHint(_ track: Track) -> String {
        switch track {
        case .episode: return "Opens episode details and chapters"
        case .upload: return "Opens the list of uploads"
        }
    }

    private func openDetails(of track: Track) {
        var path = NavigationPath()
        switch track {
        case .episode(let episode, let show):
            // Replace the stack so back from EpisodeDetail lands on the show's
            // month view (matching the drill-through and rail flows).
            let calendar = Calendar(identifier: .gregorian)
            let components = calendar.dateComponents([.year, .month], from: episode.aired_on)
            if let year = components.year, let month = components.month {
                path.append(MonthRouteKey(show: show, year: year, month: month))
            }
            path.append(EpisodeRouteKey(episode: episode, show: show))
        case .upload:
            // An upload has no page of its own.
            path.append(UploadsRouteKey())
        }
        navigation.path = path
        dismiss()
    }

    @ViewBuilder
    private var playbackControls: some View {
        if controller.phase.isBusy {
            downloadProgressControls
        } else {
            switch controller.sessionState {
            case .inactive where controller.replayConfirmNeeded:
                // The banner's button starts it.
                EmptyView()
            case .inactive where controller.isOpeningToPlay:
                connectingButton
            case .inactive where controller.needsResumeFromSnapshot:
                // The player is claimed once the audio has opened.
                resumeButton
            case .displaced:
                Button { controller.requestTakeOver() } label: {
                    Label("Take Over Playback", systemImage: "arrow.uturn.right.circle.fill")
                        .frame(maxWidth: .infinity)
                }
                .buttonStyle(.borderedProminent)
                .controlSize(.large)
                .tint(.orange)
                .disabled(!controller.canClaimSession)
            case .inactive:
                Button { controller.requestActivate() } label: {
                    Label("Start Playback", systemImage: "play.circle.fill")
                        .frame(maxWidth: .infinity)
                }
                .buttonStyle(.borderedProminent)
                .controlSize(.large)
                .disabled(!controller.canClaimSession)
            case .activating:
                connectingButton
            case .active:
                if controller.needsResumeFromSnapshot {
                    resumeButton
                } else {
                    HStack(spacing: 16) {
                        Button { controller.skip(by: -15) } label: {
                            Image(systemName: "gobackward.15")
                                .font(.title2)
                                .frame(maxWidth: .infinity)
                        }
                        .buttonStyle(.bordered)
                        .controlSize(.large)
                        .disabled(!player.hasDuration)

                        Button { controller.togglePlayback() } label: {
                            Image(systemName: playButtonSymbol)
                                .font(.title2)
                                .frame(maxWidth: .infinity)
                                .accessibilityLabel(playButtonLabel)
                        }
                        .buttonStyle(.borderedProminent)
                        .controlSize(.large)
                        .disabled(
                            !player.hasLoadedAudio
                            || player.isLoading
                            || controller.replayConfirmNeeded
                            || player.playbackUnsupported
                            || controller.isConfirmingSession
                        )

                        Button { controller.skip(by: 30) } label: {
                            Image(systemName: "goforward.30")
                                .font(.title2)
                                .frame(maxWidth: .infinity)
                        }
                        .buttonStyle(.bordered)
                        .controlSize(.large)
                        .disabled(!player.hasDuration)
                    }
                }
            }
        }
    }

    private var resumeButton: some View {
        Button { controller.resumeFromSnapshot() } label: {
            Label("Resume", systemImage: "play.circle.fill")
                .frame(maxWidth: .infinity)
        }
        .buttonStyle(.borderedProminent)
        .controlSize(.large)
    }

    private var connectingButton: some View {
        Button {} label: {
            Label("Connecting…", systemImage: "hourglass")
                .frame(maxWidth: .infinity)
        }
        .buttonStyle(.borderedProminent)
        .controlSize(.large)
        .disabled(true)
    }

    /// The hourglass is the one "Connecting…" shows: Play was tapped and
    /// waits for the server to confirm the player session.
    private var playButtonSymbol: String {
        if controller.isConfirmingSession { return "hourglass" }
        return player.isPlaying ? "pause.fill" : "play.fill"
    }

    private var playButtonLabel: String {
        if controller.isConfirmingSession { return "Checking playback session" }
        return player.isPlaying ? "Pause" : "Play"
    }

    @ViewBuilder
    private var downloadProgressControls: some View {
        VStack(spacing: 12) {
            HStack {
                Label(downloadStatusLabel, systemImage: "arrow.down.circle")
                    .font(.subheadline.weight(.medium))
                Spacer()
                Button("Cancel") { controller.cancelDownload() }
                    .buttonStyle(.bordered)
                    .controlSize(.small)
            }
            ProgressView(value: downloadFraction)
                .progressViewStyle(.linear)
        }
        .padding(12)
        .background {
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .fill(.background.secondary)
        }
        .overlay {
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .strokeBorder(Color.primary.opacity(0.08), lineWidth: 1)
        }
    }

    private var downloadFraction: Double {
        if case .downloading(let f) = controller.phase {
            return min(max(f, 0), 1)
        }
        return 0
    }

    private var downloadStatusLabel: String {
        switch controller.phase {
        case .preparing: return "Preparing…"
        case .downloading(let f): return "Downloading \(Int(f * 100))%"
        default: return "Loading…"
        }
    }

    private var markCompletedButton: some View {
        Button {
            controller.markCompleted()
        } label: {
            Label("Mark as completed", systemImage: "checkmark.circle")
                .font(.footnote)
                .foregroundStyle(.secondary)
        }
        .buttonStyle(.plain)
        .contentShape(Rectangle())
        .disabled(
            !player.hasLoadedAudio
            || player.isLoading
            || controller.replayConfirmNeeded
            || controller.sessionState != .active
            || player.playbackUnsupported
        )
        .accessibilityLabel("Mark this \(noun) as completed")
    }

    @ViewBuilder
    private var progressView: some View {
        if seekMode == .chapter, chapters.indices.contains(selectedChapterIndex) {
            chapterProgressView(index: selectedChapterIndex)
        } else {
            timelineProgressView
        }
    }

    private var timelineProgressView: some View {
        VStack(spacing: 10) {
            Slider(
                value: $scrubberProgress,
                in: 0...1,
                onEditingChanged: { editing in
                    isScrubbing = editing
                    if !editing {
                        controller.seek(toProgress: scrubberProgress)
                    }
                }
            )
            .disabled(!player.hasDuration)

            HStack {
                Text(player.formattedTime(displayElapsedSeconds))
                Spacer()
                Text(displayDurationText)
            }
            .font(.caption.monospacedDigit())
            .foregroundStyle(.secondary)

            scrubberOptions
        }
    }

    // MARK: - Chapter scrubber

    /// The scrubber for one chapter: its slider runs from the chapter's start
    /// to its end, and the buttons beside it step to the neighbouring chapters
    /// without seeking. Dragging the slider seeks into the chapter shown.
    private func chapterProgressView(index: Int) -> some View {
        let chapter = chapters[index]
        let range = scrubRange(of: chapter)
        let isPlayingHere = playheadIsIn(chapter)
        let seconds = min(max(chapterScrubSeconds, range.lowerBound), range.upperBound)
        let title = chapter.title.isEmpty ? formatMs(chapter.start) : chapter.title

        return VStack(spacing: 10) {
            HStack(spacing: 12) {
                chapterStepButton(
                    systemImage: "chevron.left",
                    label: "Previous chapter",
                    isDisabled: index == 0
                ) {
                    browse(to: index - 1)
                }

                Slider(
                    value: Binding(
                        get: { seconds },
                        set: { chapterScrubSeconds = $0 }
                    ),
                    in: range,
                    onEditingChanged: { editing in
                        isScrubbing = editing
                        if editing {
                            // Pin this chapter for the drag: if playback
                            // crosses into the next one meanwhile, the slider
                            // must not switch to it under the user's finger.
                            browsedChapterIndex = index
                        } else {
                            commitChapterScrub(in: chapter)
                        }
                    }
                )
                .disabled(!player.hasDuration)
                // The playhead is in another chapter: the thumb rests at this
                // chapter's start, dimmed, until a drag seeks into it.
                .opacity(isPlayingHere || isScrubbing ? 1 : 0.5)
                .accessibilityLabel("Position in chapter")

                chapterStepButton(
                    systemImage: "chevron.right",
                    label: "Next chapter",
                    isDisabled: index >= chapters.count - 1
                ) {
                    browse(to: index + 1)
                }
            }

            Text(title)
                .font(.caption)
                .foregroundStyle(.secondary)
                .lineLimit(1)
                .truncationMode(.tail)
                .frame(maxWidth: .infinity, alignment: .center)
                .accessibilityLabel("Chapter \(index + 1) of \(chapters.count): \(title)")

            HStack {
                Text(player.formattedTime(seconds))
                Spacer()
                Text(player.formattedTime(Double(chapter.end) / 1000))
            }
            .font(.caption.monospacedDigit())
            .foregroundStyle(.secondary)

            scrubberOptions
        }
    }

    private func chapterStepButton(
        systemImage: String,
        label: String,
        isDisabled: Bool,
        action: @escaping () -> Void
    ) -> some View {
        Button(action: action) {
            Image(systemName: systemImage)
                .font(.footnote.weight(.semibold))
                .frame(width: 16, height: 20)
        }
        .buttonStyle(.bordered)
        .disabled(isDisabled)
        .accessibilityLabel(label)
    }

    private var scrubberOptions: some View {
        HStack {
            speedMenu
            Spacer()
            if !chapters.isEmpty {
                seekModeToggle
            }
        }
    }

    private var speedMenu: some View {
        Menu {
            Picker("Speed", selection: Binding(
                get: { player.speed },
                set: { player.setSpeed($0) }
            )) {
                ForEach(AudioPlayerViewModel.speeds, id: \.self) { speed in
                    Text(speedText(speed)).tag(speed)
                }
            }
        } label: {
            Label(speedText(player.speed), systemImage: "gauge.with.dots.needle.50percent")
                .font(.footnote.weight(.medium).monospacedDigit())
                .padding(.vertical, 6)
                .contentShape(Rectangle())
        }
        .accessibilityLabel("Playback speed")
        .accessibilityValue(speedText(player.speed))
    }

    /// "1×", "1.25×".
    private func speedText(_ speed: Float) -> String {
        "\(speed.formatted())×"
    }

    private var seekModeToggle: some View {
        Button(seekMode == .chapter ? "Show full timeline" : "Show chapter view") {
            if seekMode == .chapter {
                seekMode = .timeline
            } else {
                // Back to the chapter being played, wherever the user had
                // stepped to before.
                browsedChapterIndex = nil
                seekMode = .chapter
            }
        }
        .buttonStyle(.plain)
        .font(.footnote)
        .foregroundStyle(.secondary)
    }

    private var elapsedMs: Int {
        Int((displayElapsedSeconds * 1000).rounded())
    }

    private func playheadIsIn(_ chapter: Chapter) -> Bool {
        let ms = elapsedMs
        return ms >= chapter.start && ms < chapter.end
    }

    /// The chapter the playhead is in; between chapters, the one before it.
    private var followedChapterIndex: Int {
        let ms = elapsedMs
        if let playing = chapters.firstIndex(where: { ms >= $0.start && ms < $0.end }) {
            return playing
        }
        return chapters.lastIndex(where: { $0.start <= ms }) ?? 0
    }

    private var selectedChapterIndex: Int {
        if let browsed = browsedChapterIndex, chapters.indices.contains(browsed) {
            return browsed
        }
        return followedChapterIndex
    }

    /// Show `index` in the scrubber. Stepping back onto the chapter being
    /// played resumes following playback.
    private func browse(to index: Int) {
        guard chapters.indices.contains(index) else { return }
        browsedChapterIndex = index == followedChapterIndex ? nil : index
    }

    private func scrubRange(of chapter: Chapter) -> ClosedRange<Double> {
        let lower = Double(chapter.start) / 1000
        // A Slider needs a non-empty range, whatever the chapter data says.
        return lower...max(Double(chapter.end) / 1000, lower + 1)
    }

    /// Where the chapter slider sits when it is not being dragged: at the
    /// playhead inside the chapter shown, else at that chapter's start.
    private var chapterRestingSeconds: Double {
        guard chapters.indices.contains(selectedChapterIndex) else { return 0 }
        let chapter = chapters[selectedChapterIndex]
        return playheadIsIn(chapter) ? displayElapsedSeconds : Double(chapter.start) / 1000
    }

    private func commitChapterScrub(in chapter: Chapter) {
        let range = scrubRange(of: chapter)
        let seconds = min(max(chapterScrubSeconds, range.lowerBound), range.upperBound)
        let targetMs = Int((seconds * 1000).rounded())
        controller.seek(toMilliseconds: targetMs)
        // Keep showing the chapter the seek lands in until the player reports
        // the new position. Dragging to the very end lands in the next chapter.
        let landed = chapters.firstIndex(where: { targetMs >= $0.start && targetMs < $0.end })
        browse(to: landed ?? selectedChapterIndex)
    }

    // Before the audio asset loads (fresh launch, pre-resume) the player reports
    // zero elapsed/duration. Fall back to the saved snapshot position so the
    // slider and time labels show where playback will resume instead of 0:00.

    private var displayProgressFraction: Double {
        if player.hasDuration { return player.progress }
        if let resume = controller.snapshotResumeSeconds,
           let duration = controller.snapshotDurationSeconds, duration > 0 {
            return min(max(resume / duration, 0), 1)
        }
        return 0
    }

    private var displayElapsedSeconds: Double {
        if player.hasDuration { return player.elapsedTime }
        return controller.snapshotResumeSeconds ?? player.elapsedTime
    }

    private var displayDurationText: String {
        if player.hasDuration { return player.formattedTime(player.duration) }
        if let duration = controller.snapshotDurationSeconds {
            return player.formattedTime(duration)
        }
        return "--:--"
    }

    /// What messages call the current track.
    private var noun: String { controller.currentTrack?.noun ?? "track" }

    private var replayText: String {
        let reset = "You've finished this \(noun). Replay from the beginning to listen again — this resets the saved position"
        // Uploads are not in Continue listening.
        if case .upload = controller.currentTrack { return reset + "." }
        return reset + " and moves it back to Continue listening."
    }

    private var unplayableBanner: some View {
        VStack(alignment: .leading, spacing: 6) {
            Label("Cannot play this \(noun)", systemImage: "exclamationmark.triangle.fill")
                .font(.subheadline.weight(.semibold))
                .foregroundStyle(.red)
            Text("The audio file could not be opened or does not report a finite duration, so progress and completion can't be tracked. Playback is disabled.")
                .font(.footnote)
                .foregroundStyle(.secondary)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(12)
        .background {
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .fill(Color.red.opacity(0.1))
        }
        .overlay {
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .strokeBorder(Color.red.opacity(0.4), lineWidth: 1)
        }
    }

    private var replayConfirmBanner: some View {
        VStack(alignment: .leading, spacing: 8) {
            Label("\(noun.capitalized) already completed", systemImage: "checkmark.circle.fill")
                .font(.subheadline.weight(.semibold))
                .foregroundStyle(.orange)
            Text(replayText)
                .font(.footnote)
                .foregroundStyle(.secondary)
            Button { controller.confirmReplay() } label: {
                Label("Replay from beginning", systemImage: "arrow.counterclockwise")
                    .frame(maxWidth: .infinity)
            }
            .buttonStyle(.borderedProminent)
            .controlSize(.regular)
            .disabled(controller.sessionState != .active && controller.sessionState != .inactive)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(12)
        .background {
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .fill(Color.yellow.opacity(0.1))
        }
        .overlay {
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .strokeBorder(Color.yellow.opacity(0.4), lineWidth: 1)
        }
    }

    private var statusView: some View {
        VStack(alignment: .leading, spacing: 8) {
            if let loadError = controller.loadError {
                Label(loadError, systemImage: "exclamationmark.triangle")
                    .foregroundStyle(.red)
                    .font(.subheadline)
            } else if controller.sessionState == .displaced {
                Label("Another device is playing. Take over to continue.", systemImage: "arrow.uturn.right")
                    .foregroundStyle(.orange)
                    .font(.subheadline)
            } else if controller.sessionState == .active {
                HStack(spacing: 12) {
                    if player.hasLoadedAudio {
                        Label(player.statusMessage, systemImage: player.isLoading ? "hourglass" : "waveform")
                            .foregroundStyle(.secondary)
                            .font(.subheadline)
                    }
                    Spacer(minLength: 12)
                    if !controller.replayConfirmNeeded, !player.playbackUnsupported {
                        markCompletedButton
                    }
                }
            }
        }
    }

    private var groupedBackground: Color {
        Color(.systemGroupedBackground)
    }
}
