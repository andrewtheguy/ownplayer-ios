//
//  PlaybackController.swift
//  ownplayer-app
//
//  Created by it3 on 5/1/26.
//

import Combine
import Foundation
import UIKit

enum SessionState {
    case inactive
    case activating
    case active
    case displaced
}

enum PlaybackPhase: Equatable {
    case idle
    case preparing
    case downloading(Double)
    case ready
    case offline

    var isBusy: Bool {
        switch self {
        case .preparing, .downloading: return true
        default: return false
        }
    }
}

@MainActor
final class PlaybackController: ObservableObject {
    let auth: AuthViewModel
    let player = AudioPlayerViewModel()
    let downloader: AudioDownloader

    /// The episode or upload that is played, or was last.
    @Published private(set) var currentTrack: Track?
    @Published private(set) var sessionState: SessionState = .inactive
    @Published private(set) var loadError: String?
    @Published private(set) var replayConfirmNeeded: Bool = false
    @Published private(set) var phase: PlaybackPhase = .idle
    @Published private(set) var isOffline: Bool = false
    /// Play was asked for and waits for the server to confirm the player
    /// session, for long enough to be worth showing.
    @Published private(set) var isConfirmingSession: Bool = false
    /// The track Play was pressed for while no player session is held. It is
    /// claimed, and the track started, once its audio has opened: not before,
    /// because claiming stops another device, and a file that cannot be
    /// played is no reason to.
    @Published private var startsWhenOpened: TrackID?
    /// Play was asked for the current track, and waits for the player session
    /// to be claimed, which then starts it. A claim starts nothing else: what
    /// the last run left, or was paused, stays silent.
    @Published private(set) var startsOnClaim: Bool = false
    @Published private(set) var cachedChapters: [Chapter] = []
    /// File extension of the audio file backing the current snapshot
    /// (e.g. "mp3", "m4a", "ogg"). Mirrors `cachedSnapshot.downloadedFileExtension`
    /// so views can react without reaching into the private snapshot.
    @Published private(set) var currentAudioFormat: String?
    @Published var isExpanded: Bool = false
    /// Bumped each time a completion lands durably on the server (either via
    /// the natural-end save or a queued-flush retry). Views that show
    /// "in-progress" or "recently completed" rails observe this so they refresh
    /// immediately instead of waiting for their own polling timer.
    @Published private(set) var completionTick: Int = 0
    /// Bumped on the first successful progress save for a newly selected
    /// track. Lets the home rails surface the new entry at the top of
    /// "Continue listening" right away, without firing on every routine
    /// 5-second progress tick during long playback.
    @Published private(set) var currentTrackTick: Int = 0

    /// When the server last accepted a progress write from this app, for the
    /// status sheet; kept across launches, until sign-out. Not published: it
    /// changes with every save, and the sheet reads it when it refreshes.
    private(set) var lastProgressSyncedAt: Date?
    private static let lastProgressSyncedAtKey = "playback.lastProgressSyncedAt"
    /// Progress writes kept back for when the server can be reached again.
    var pendingProgressCount: Int { pendingProgressStore?.entries.count ?? 0 }

    private var cancellables = Set<AnyCancellable>()
    private var progressTask: Task<Void, Never>?
    private var inflightPlayTask: Task<Void, Never>?
    private var lastSavedPositionMs: Int = -1
    private var lastTickedTrack: TrackID?
    private var resumePositionMs: Int = 0
    /// Where the user chose to start a track that is not playing yet: at its
    /// beginning, for a replay, or at a chapter. What the server says of it
    /// on the way there, that it is completed and where it stopped, is not
    /// what it starts from.
    private var chosenStart: (track: TrackID, positionMs: Int)?
    private var suppressNextPauseProgressSave = false
    /// The track whose completion, manual or at its natural end, is being
    /// saved. Until it is, the track does not start again, and nothing
    /// writes it as incomplete behind its completion: not the pause a manual
    /// one causes, and not another track opened meanwhile.
    private var completingTrack: TrackID?
    /// The current track, once the server has answered a write for it with
    /// 404: it was deleted while its local copy plays on. Nothing more is
    /// sent for it, and its end counts as recorded.
    private var goneTrack: TrackID?
    /// The last progress write asked for, which the next one waits for
    /// (`sendInOrder`).
    private var lastProgressWrite: Task<Bool, Never>?
    /// The latest write `saveProgress` asked for. An older one of that
    /// track still waiting is not sent.
    private var latestWrite: (track: TrackID?, number: Int) = (nil, 0)
    /// Counts sign-outs. A session claim answered after one belongs to a
    /// sign-in that is over, and must leave nothing behind for the next.
    private var signOuts = 0
    /// The start that is waiting for its session check, if one is. There is
    /// one at a time: asked for again meanwhile, it is the same start. One
    /// that waits for a claim is `startsOnClaim`. Set to nil
    /// (`withdrawPendingStart`) by whatever makes it unwanted before the
    /// answer is in, so the answer starts nothing.
    private var pendingStart: UUID?
    private static let progressSaveInterval: UInt64 = 5_000_000_000
    private static let sessionCheckIndicatorDelay: UInt64 = 300_000_000

    private let snapshotStore: PlaybackSnapshotStore?
    private let pendingProgressStore: PendingProgressStore?
    /// Mirror of the on-disk snapshot. Read instead of calling
    /// `snapshotStore.load()` on the hot path (every 5 s progress save).
    /// Kept in sync with disk: assigned in init from the initial load and
    /// after every successful `store.save(...)`; cleared on logout.
    private var cachedSnapshot: PlaybackSnapshot?

    private let defaults: UserDefaults

    /// `storage` is where the snapshot, the queue and the audio are kept:
    /// Application Support, unless a test gives a directory of its own.
    init(auth: AuthViewModel, storage: URL? = nil, defaults: UserDefaults = .standard) {
        self.auth = auth
        self.defaults = defaults
        self.downloader = AudioDownloader(storage: storage)
        self.snapshotStore = try? PlaybackSnapshotStore(storage: storage)
        self.pendingProgressStore = try? PendingProgressStore(storage: storage)
        self.lastProgressSyncedAt =
            defaults.object(forKey: Self.lastProgressSyncedAtKey) as? Date
        sessionState = auth.playerSessionToken != nil ? .active : .inactive

        // Lock-screen / Control Center "start playback" commands, and the end
        // of an interruption, start audio the way the app's own Play does:
        // not while the session isn't active, and not before the server has
        // confirmed it. Started by the player itself, a Play tap would resume
        // audio on a session another device holds, or while sessionState is
        // .displaced and the in-app UI shows "Take over".
        player.onStartRequested = { [weak self] in
            self?.requestStart()
        }
        // A Pause that finds nothing playing is for a start still waiting
        // for its check, or for a claim: without this the audio would start
        // after it.
        player.onPauseWhilePaused = { [weak self] in
            self?.withdrawPendingStart()
        }
        player.onSkipRequested = { [weak self] seconds in
            self?.skip(by: seconds)
        }
        player.onSeekRequested = { [weak self] seconds in
            self?.seek(toMilliseconds: Int(seconds * 1000))
        }
        player.setRemotePlayCommandEnabled(canControlPlayback)

        // Hydrate the Now Playing UI from the on-disk snapshot before any
        // network call. The mini bar renders immediately even offline; the
        // user must still tap play to claim a session and start audio.
        let initialSnapshot = snapshotStore?.load()
        self.cachedSnapshot = initialSnapshot
        if let snapshot = initialSnapshot {
            currentTrack = snapshot.track
            cachedChapters = snapshot.chapters
            resumePositionMs = snapshot.progress.position_ms
            replayConfirmNeeded = snapshot.progress.completed
            currentAudioFormat = snapshot.downloadedFileExtension
        }

        // Heartbeat / external clear: any token transition while we're active or
        // mid-activation flips us to .displaced and pauses. Idempotent if already there.
        auth.$playerSessionToken
            .removeDuplicates()
            .dropFirst()
            .sink { [weak self] newToken in
                guard let self else { return }
                if newToken == nil,
                   self.sessionState == .active || self.sessionState == .activating {
                    self.handleDisplacement()
                }
            }
            .store(in: &cancellables)

        // Sign-out: bearer token cleared (logout, 401). Reset playback so the
        // mini bar disappears and audio stops.
        auth.$token
            .removeDuplicates()
            .dropFirst()
            .sink { [weak self] newToken in
                guard let self, newToken == nil else { return }
                self.resetForLogout()
            }
            .store(in: &cancellables)

        // Pause/play edges drive the periodic progress timer + flush-on-pause.
        player.$isPlaying
            .removeDuplicates()
            .dropFirst()
            .sink { [weak self] isPlaying in
                guard let self else { return }
                self.auth.playbackChanged(isPlaying: isPlaying)
                if isPlaying {
                    self.startProgressTimer()
                } else {
                    self.stopProgressTimer()
                    if self.suppressNextPauseProgressSave {
                        self.suppressNextPauseProgressSave = false
                    } else {
                        Task { await self.saveProgressIfActive() }
                    }
                }
            }
            .store(in: &cancellables)

        // Natural end of playback: a single progress save with completed=true,
        // then surface the replay-confirm gate so the next periodic tick (which
        // would write completed=false under the new EXCLUDED.completed upsert
        // semantics) doesn't silently un-complete the track.
        player.$hasFinishedPlayback
            .removeDuplicates()
            .dropFirst()
            .sink { [weak self] finished in
                guard let self, finished else { return }
                Task { await self.saveCompletion() }
            }
            .store(in: &cancellables)

        // Surface "cannot be opened" and "duration unknown / Infinity / 0"
        // assets as a load error so the now-playing sheet can render the
        // unplayable banner.
        player.$playbackUnsupported
            .removeDuplicates()
            .dropFirst()
            .sink { [weak self] unsupported in
                guard let self, unsupported else { return }
                self.loadError = "This \(self.currentNoun) can't be played."
            }
            .store(in: &cancellables)

        // The audio of a track that waits to be started has opened, or could
        // not be. In a task: the player says which only after this.
        player.$isLoading
            .removeDuplicates()
            .dropFirst()
            .sink { [weak self] isLoading in
                guard let self, !isLoading else { return }
                Task { self.startOpenedTrack() }
            }
            .store(in: &cancellables)

        // Mirror canControlPlayback onto the lock-screen / Control Center
        // play & toggle commands. Disabled buttons render grayed out and
        // can't fire, complementing the in-handler gate.
        Publishers.CombineLatest3(
            $sessionState,
            $replayConfirmNeeded,
            player.$playbackUnsupported
        )
        .map { state, replayNeeded, unsupported in
            state == .active && !replayNeeded && !unsupported
        }
        .removeDuplicates()
        .sink { [weak self] enabled in
            self?.player.setRemotePlayCommandEnabled(enabled)
        }
        .store(in: &cancellables)
    }

    // MARK: - Public API

    var currentTrackID: TrackID? { currentTrack?.id }

    /// What messages call the current track.
    private var currentNoun: String { currentTrack?.noun ?? "track" }

    /// Load a track and start it: from where it was left, or at `startMs`,
    /// in place of any start chosen for it before. While another device has
    /// the player session the track is only shown: nothing is downloaded
    /// before the claim, which then goes on from here.
    /// `expanding` shows the full player meanwhile.
    func play(_ track: Track, from startMs: Int? = nil, expanding: Bool = true) {
        // Cancel any prior in-flight download/prepare so a rapid-tap of a new
        // track supersedes the old one cleanly.
        inflightPlayTask?.cancel()
        inflightPlayTask = Task { [weak self] in
            await self?.beginPlay(track, from: startMs, expanding: expanding)
        }
    }

    /// Play a track from one of its chapters: a seek when it is loaded and
    /// playable here, else a start at that position.
    func playChapter(_ chapter: Chapter, of track: Track) {
        guard currentTrackID == track.id, canControlPlayback, player.hasDuration else {
            play(track, from: chapter.start)
            return
        }
        seek(toMilliseconds: chapter.start)
        requestStart()
    }

    func cancelDownload() {
        inflightPlayTask?.cancel()
        inflightPlayTask = nil
        downloader.cancelActive()
        startsOnClaim = false
        if phase.isBusy {
            phase = .idle
        }
    }

    func updateCachedChapters(_ chapters: [Chapter]) {
        cachedChapters = chapters
        persistSnapshot()
    }

    /// Kick off the download-and-prepare flow for the track hydrated from the
    /// on-disk snapshot. Used by the mini bar / sheet when the app launches
    /// with a known last track but no audio loaded yet.
    func resumeFromSnapshot(expanding: Bool = true) {
        guard let track = currentTrack else { return }
        // Where a replay or a chapter asked for it, if that did not get as
        // far as playing.
        let chosen = chosenStart?.track == track.id ? chosenStart?.positionMs : nil
        play(track, from: chosen, expanding: expanding)
    }

    /// The mini bar's Play. It starts what is there, and claims the player
    /// session for it when none is held.
    func playFromMiniBar() {
        if !player.hasLoadedAudio {
            resumeFromSnapshot(expanding: false)
        } else if sessionState == .inactive {
            requestActivate()
        } else {
            togglePlayback()
        }
    }

    /// The track is the one this app plays, or has paused. "Here" because the
    /// player session may be another device's: never for what that one plays,
    /// nor for a track that is only shown, is completed or cannot be played.
    func isPlayingHere(_ track: TrackID) -> Bool {
        currentTrackID == track
            && sessionState == .active
            && !needsResumeFromSnapshot
            && !replayConfirmNeeded
            && !player.playbackUnsupported
            && loadError == nil
    }

    /// Whether taking over also starts the current track.
    var takeOverPlays: Bool { startsOnClaim && !replayConfirmNeeded }

    /// Play was pressed, and waits for the audio to open.
    var isOpeningToPlay: Bool {
        startsWhenOpened != nil && startsWhenOpened == currentTrackID
    }

    /// True when the snapshot has hydrated the UI but the player hasn't been
    /// prepared yet (typical fresh-launch state).
    var needsResumeFromSnapshot: Bool {
        currentTrack != nil && !player.hasLoadedAudio && !phase.isBusy
    }

    /// Saved playhead (seconds) for the current track, taken from the on-disk
    /// snapshot. Surfaced so the mini bar / now-playing sheet can render the
    /// resume position before the audio asset loads and the player starts
    /// reporting its own elapsed/duration. nil when there's no matching snapshot.
    var snapshotResumeSeconds: Double? {
        guard let snapshot = cachedSnapshot,
              snapshot.track.id == currentTrackID else { return nil }
        return Double(snapshot.progress.position_ms) / 1000
    }

    /// Saved total duration (seconds) for the current track from the snapshot,
    /// or nil when the snapshot hasn't recorded a usable duration yet. Companion
    /// to [[snapshotResumeSeconds]] for pre-load progress rendering.
    var snapshotDurationSeconds: Double? {
        guard let snapshot = cachedSnapshot,
              snapshot.track.id == currentTrackID,
              let durationMs = snapshot.progress.duration_ms,
              durationMs > 0 else { return nil }
        return Double(durationMs) / 1000
    }

    func togglePlayback() {
        if player.isPlaying {
            guard canControlPlayback else { return }
            player.togglePlayback()
        } else {
            requestStart()
        }
    }

    /// Start audio, for the app's own Play and for the player's
    /// `onStartRequested`.
    private func requestStart() {
        // The claim on its way starts it, once the position is known.
        if sessionState == .activating, player.hasLoadedAudio {
            startsOnClaim = true
            return
        }
        guard canControlPlayback, !isCompletingCurrent, !player.isPlaying else { return }
        // At its end without the replay gate, its completion was refused.
        // Nothing is left to play: Play is the retry `saveCompletion` offers.
        if player.hasFinishedPlayback {
            loadError = nil
            Task { await self.saveCompletion() }
            return
        }
        guard let start = registerPendingStart() else { return }
        Task { await self.startIfSessionHeld(start) }
    }

    /// Makes a new start the one that waits, unless one already does. Done
    /// by the caller before anything is scheduled or awaited: a Pause that
    /// comes right behind the Play finds the start there to withdraw.
    private func registerPendingStart() -> UUID? {
        guard pendingStart == nil else { return nil }
        let start = UUID()
        pendingStart = start
        return start
    }

    private func withdrawPendingStart() {
        pendingStart = nil
        isConfirmingSession = false
        startsWhenOpened = nil
        startsOnClaim = false
    }

    private func startOpenedTrack() {
        guard isOpeningToPlay, !player.isLoading else { return }
        startsWhenOpened = nil
        guard player.hasLoadedAudio, !player.playbackUnsupported else { return }
        switch sessionState {
        case .inactive: requestActivate()
        // Claimed meanwhile, or about to be, for something other than
        // playing this.
        case .active, .activating: requestStart()
        case .displaced: break
        }
    }

    /// Start audio once the server has confirmed that this app still holds
    /// the player session. Every start goes through here, except the one
    /// right after a claim, which is that confirmation.
    ///
    /// `sessionState == .active` is not enough to go by: it is what the app
    /// last heard, and another device may have taken playback over since,
    /// while this app was in the background or between two heartbeats.
    /// Started on that, audio would play until the first progress write was
    /// refused, a few seconds in. When the check learns nothing (offline, no
    /// answer in time) audio starts as before, and the next progress write
    /// that gets through settles it.
    ///
    /// One start waits at a time (`pendingStart`). Withdrawn while it waits,
    /// by a Pause, another track, a completion or sign-out, it starts
    /// nothing: otherwise the answer would start audio after the user had
    /// moved on.
    private func startIfSessionHeld(_ start: UUID) async {
        guard pendingStart == start else { return }
        let track = currentTrackID
        // Shown only when the answer takes a moment, so that a quick one
        // does not flash the controls.
        let indicator = Task { [weak self] in
            try? await Task.sleep(nanoseconds: Self.sessionCheckIndicatorDelay)
            guard let self, !Task.isCancelled, self.pendingStart == start else { return }
            self.isConfirmingSession = true
        }
        defer { indicator.cancel() }
        // From the lock screen the app may be in the background, where iOS
        // suspends one that plays nothing: keep it running for the check.
        let backgroundTask = UIApplication.shared.beginBackgroundTask(withName: "session-check")
        defer {
            if backgroundTask != .invalid {
                UIApplication.shared.endBackgroundTask(backgroundTask)
            }
        }

        let check = await auth.checkPlayerSession(beforePlayback: true)
        // Withdrawn while waiting. A start asked for since is another one,
        // and the indicator is its own.
        guard pendingStart == start else { return }
        withdrawPendingStart()
        // A displacement has flipped sessionState by now, through the token.
        // The rest may have changed while waiting too: a download cancelled,
        // a completion being saved.
        guard check != .displaced,
              !Task.isCancelled,
              currentTrackID == track,
              canControlPlayback,
              !isCompletingCurrent,
              !player.isPlaying else { return }
        player.togglePlayback()
    }

    func skip(by seconds: Double) {
        guard canControlPlayback else { return }
        player.skip(by: seconds)
        Task { await saveProgressIfActive() }
    }

    func seek(toProgress progress: Double) {
        guard canControlPlayback else { return }
        player.seek(to: progress)
        Task { await saveProgressIfActive() }
    }

    func seek(toMilliseconds ms: Int) {
        guard canControlPlayback else { return }
        guard player.hasDuration else { return }
        player.seek(toSeconds: Double(ms) / 1000)
        Task { await saveProgressIfActive() }
    }

    private var canControlPlayback: Bool {
        sessionState == .active && !replayConfirmNeeded && !player.playbackUnsupported
    }

    private var isCompletingCurrent: Bool {
        completingTrack != nil && completingTrack == currentTrackID
    }

    func confirmReplay() {
        guard replayConfirmNeeded, let track = currentTrackID,
              sessionState == .active || sessionState == .inactive else { return }
        replayConfirmNeeded = false
        resumePositionMs = 0
        lastSavedPositionMs = -1
        if player.hasLoadedAudio {
            player.setResumePosition(toSeconds: 0)
            if sessionState == .active {
                requestStart()
            } else {
                chosenStart = (track, 0)
                startsWhenOpened = track
                startOpenedTrack()
            }
            return
        }
        // Nothing to start yet: the track a launch put on screen, or one
        // still on its way. It is loaded as for any start, which plays it.
        chosenStart = (track, 0)
        if !phase.isBusy {
            resumeFromSnapshot()
        }
    }

    func markCompleted() {
        guard sessionState == .active,
              currentTrack != nil,
              !replayConfirmNeeded,
              !player.playbackUnsupported,
              !isCompletingCurrent else { return }
        completingTrack = currentTrackID
        withdrawPendingStart()
        if player.isPlaying {
            player.togglePlayback()
        }
        Task { [weak self] in
            await self?.performManualCompletion()
        }
    }

    /// Whether the completion was recorded: by the server, or offline in the
    /// snapshot and the queue.
    @discardableResult
    private func performManualCompletion() async -> Bool {
        await saveCompletionOfCurrentTrack(
            failureMessage: "Couldn't mark this \(currentNoun) complete. Try again."
        )
    }

    /// Save the current track as completed, and show its replay gate, or
    /// `failureMessage` when the server refused while it could be reached.
    /// The gate and the message are for that track: when another one was
    /// opened while the write was out, neither is shown.
    private func saveCompletionOfCurrentTrack(failureMessage: String) async -> Bool {
        let track = currentTrackID
        completingTrack = track
        let positionMs = max(0, Int(player.elapsedTime * 1000))
        let durationMs = player.hasDuration ? Int(player.duration * 1000) : nil
        let succeeded = await saveProgress(
            positionMs: positionMs,
            durationMs: durationMs,
            completed: true
        )?.value ?? false
        if completingTrack == track {
            completingTrack = nil
        }
        // Recorded by the server, or offline: the snapshot says completed and
        // the entry is queued, so the track is finished as far as the user
        // is concerned. So it is when the server no longer has the track, and
        // no retry can record it. Another failure while online (a
        // displacement, a server error) is neither.
        let recorded = succeeded || isOffline || (track != nil && track == goneTrack)
        guard currentTrackID == track else { return recorded }
        if recorded {
            replayConfirmNeeded = true
        } else if sessionState == .active {
            loadError = failureMessage
        }
        return recorded
    }

    /// Mark an arbitrary episode complete from outside the now-playing UI.
    /// If the episode matches the active session, routes through the same
    /// in-session path as [[markCompleted]] so the player pauses and the
    /// replay-confirm flow engages. Otherwise issues a one-shot progress
    /// write and bumps [[completionTick]] so the rails refresh.
    @discardableResult
    func markEpisodeCompleted(
        episodeId: Int,
        positionMs: Int,
        durationMs: Int?
    ) async -> Bool {
        let track = TrackID.episode(episodeId)
        if currentTrackID == track,
           sessionState == .active,
           !replayConfirmNeeded,
           !player.playbackUnsupported,
           !isCompletingCurrent {
            completingTrack = track
            withdrawPendingStart()
            if player.isPlaying { player.togglePlayback() }
            return await performManualCompletion()
        }

        guard let client = APIClient(auth: auth),
              let token = auth.playerSessionToken else { return false }
        return await sendInOrder { [self] in
            let sentAt = Date()
            do {
                try await client.saveProgress(
                    track: track,
                    playerToken: token,
                    positionMs: positionMs,
                    durationMs: durationMs,
                    completed: true
                )
                discardSupersededPendingProgress(track: track, sentAt: sentAt)
                noteProgressSynced(by: client)
                completionTick &+= 1
                return true
            } catch APIError.sessionDisplaced {
                handleRefusedWrite(playerToken: token)
                return false
            } catch APIError.unauthorized {
                auth.logout()
                return false
            } catch {
                return false
            }
        }.value
    }

    /// Delete an episode's progress on the server because the user asked. In
    /// order behind the writes still out, and with what is queued for the
    /// episode forgotten: one of them sent afterwards would bring the
    /// progress back.
    func deleteProgress(episodeId: Int, client: APIClient, playerToken: String) async throws {
        var failure: Error?
        _ = await sendInOrder { [self] in
            do {
                try await client.deleteProgress(episodeId: episodeId, playerToken: playerToken)
                pendingProgressStore?.remove(track: .episode(episodeId), recordedAtOrBefore: Date())
                return true
            } catch {
                failure = error
                return false
            }
        }.value
        if let failure { throw failure }
    }

    func expand() {
        isExpanded = true
    }

    /// Claiming takes playback from another device: not for a file that cannot
    /// be played here, or is still being opened to find out. With no audio
    /// loaded there is nothing to wait for.
    var canClaimSession: Bool {
        !player.isLoading && !player.playbackUnsupported
    }

    /// Claim the player session and play the current track.
    func requestActivate() {
        guard canClaimSession else { return }
        startsOnClaim = true
        Task { await claim() }
    }

    /// Take playback back from another device. The current track starts only
    /// if that was asked for (`startsOnClaim`).
    func requestTakeOver() {
        guard canClaimSession else { return }
        Task { await claim() }
    }

    /// Claim the player session without playing anything, for a change only
    /// its holder may make. Whether it is held now.
    func claimSession() async -> Bool {
        if sessionState == .active {
            // An offline start is active without a token (`claim`).
            if auth.playerSessionToken == nil {
                await claimForOfflineStart()
            }
        } else {
            startsOnClaim = false
            await claim(allowingOffline: false)
        }
        return auth.playerSessionToken != nil && sessionState == .active
    }

    // MARK: - Track swap

    private func beginPlay(_ track: Track, from startMs: Int?, expanding: Bool) async {
        // A start still waiting was for what is loaded now. This one asks
        // again once its own audio is.
        withdrawPendingStart()
        if let prior = currentTrackID, prior != track.id {
            // Snapshot prior position before clearing the old player. The
            // controller saves this progress explicitly, so suppress the pause
            // sink that player.stop() would otherwise schedule for the swap.
            let positionMs = max(0, Int(player.elapsedTime * 1000))
            let durationMs = player.hasDuration ? Int(player.duration * 1000) : nil
            // With no audio loaded the player's position is 0, not the prior
            // track's: right after launch, when the track comes from the
            // snapshot, and while it is still downloading.
            let hasPosition = player.hasLoadedAudio
            stopPlayerForTrackSwap()
            // A completed track keeps its completion, one still being saved
            // included: this write carries completed=false and would put it
            // back in Continue listening.
            // Not waited for: with the network gone it takes a minute to
            // fail, and the new track is shown now.
            if hasPosition, !replayConfirmNeeded, completingTrack != prior {
                saveProgress(positionMs: positionMs, durationMs: durationMs, completed: false)
            }
            if Task.isCancelled { return }
        }

        let isSameTrack = currentTrackID == track.id
        currentTrack = track
        if !isSameTrack {
            cachedChapters = track.chapters
            currentAudioFormat = nil
            goneTrack = nil
            forgetPosition()
        }
        chosenStart = startMs.map { (track.id, $0) }
        loadError = nil
        if expanding {
            isExpanded = true
        }

        // Another device has the session, or a claim is on its way, which
        // settles the state itself. The claim takes it up from here. The same
        // track keeps its replay gate meanwhile, unless a start was chosen:
        // its audio may be loaded, and the claim then goes on with that.
        if sessionState == .displaced || sessionState == .activating {
            if chosenStart != nil { replayConfirmNeeded = false }
            phase = .idle
            startsOnClaim = true
            return
        }

        forgetPosition()
        phase = .preparing
        // An offline start is active without a token (claim), and
        // prepares its audio through here: it stays active. Only for
        // that track: another one may be picked with the network back, and
        // would then play and queue its progress without ever claiming.
        let activeOffline = sessionState == .active && isOffline && isSameTrack
        if !activeOffline {
            sessionState = auth.playerSessionToken != nil ? .active : .inactive
        }

        if Task.isCancelled { return }

        await fetchResumeAndPrepare(track)
    }

    /// Where the current track was left is read anew.
    private func forgetPosition() {
        replayConfirmNeeded = false
        resumePositionMs = 0
        lastSavedPositionMs = -1
    }

    private func fetchResumeAndPrepare(_ track: Track) async {
        guard let client = APIClient(auth: auth) else {
            loadError = "Not signed in."
            phase = .idle
            return
        }

        // What this app is sending goes first (this may be the track it was
        // playing a moment ago), and then what it could not send. Cancelled
        // meanwhile, this start shows and does nothing more.
        _ = await lastProgressWrite?.value
        if Task.isCancelled { return }
        await sendQueuedProgress(client: client)
        if Task.isCancelled { return }

        // Step 1: fetch saved progress. On transport failure, fall back to the
        // snapshot's progress for this track (so offline resume still works).
        var progressFetched = false
        do {
            let progress = try await latestProgress(track: track.id, client: client)
            replayConfirmNeeded = progress.completed
            resumePositionMs = progress.position_ms
            progressFetched = true
            isOffline = false
            // An offline start (claim) is active without a
            // token, and the server has just answered: playing on would
            // never claim the session, and would queue progress the server
            // is there to take. It is claimed once the audio has opened.
            if auth.playerSessionToken == nil, sessionState == .active {
                sessionState = .inactive
            }
        } catch APIError.unauthorized {
            auth.logout()
            phase = .idle
            return
        } catch APIError.unsupportedAPIVersion {
            // APIClient has already ended the session.
            phase = .idle
            return
        } catch APIError.transport {
            isOffline = true
            // Fall through to snapshot fallback below.
        } catch {
            replayConfirmNeeded = false
            resumePositionMs = 0
        }

        if Task.isCancelled { return }

        let snapshotOfTrack = cachedSnapshot?.track.id == track.id ? cachedSnapshot : nil
        if !progressFetched, let snapshot = snapshotOfTrack {
            replayConfirmNeeded = snapshot.progress.completed
            resumePositionMs = snapshot.progress.position_ms
        }
        if let chosenStart, chosenStart.track == track.id {
            replayConfirmNeeded = false
            resumePositionMs = chosenStart.positionMs
        } else if !progressFetched, snapshotOfTrack == nil {
            // Where the track was left is not known. Played from its
            // beginning, it would lose the position the server has.
            loadError = "Couldn't read where you left off. Try again."
            phase = .idle
            return
        }

        // Persist the snapshot now that we have the latest known progress, even
        // if the audio file isn't on disk yet — the mini bar should show the
        // correct resume time as soon as possible. Pull duration_ms from the
        // in-memory cache so we don't hit disk twice in a row.
        persistSnapshot(progressOverride: ProgressResponse(
            position_ms: resumePositionMs,
            duration_ms: snapshotOfTrack?.progress.duration_ms,
            completed: replayConfirmNeeded,
            last_played_at: nil
        ))

        // Step 2: ensure the audio is on disk.
        guard let remoteURL = client.audioStreamURL(track: track.id) else {
            loadError = "Could not build audio URL."
            phase = .idle
            return
        }

        // A file already on disk is returned without a request, which says
        // nothing about the network.
        let wasCached = downloader.cachedFileURL(track: track.id) != nil
        // Another device may have taken the session over since this app last
        // heard, and a download is for the one that plays: the server is
        // asked first. If so the displacement has cancelled this start. (With
        // the file on disk the start itself asks, below.)
        if !wasCached, auth.playerSessionToken != nil {
            _ = await auth.checkPlayerSession()
            if Task.isCancelled { return }
        }
        let localURL: URL
        do {
            phase = .downloading(0)
            localURL = try await downloader.ensureDownloaded(
                track: track.id,
                remoteURL: remoteURL,
                bearerToken: client.bearerToken
            ) { [weak self] fraction in
                guard let self else { return }
                self.phase = .downloading(fraction)
            }
            if !wasCached {
                isOffline = false
            }
        } catch AudioDownloader.DownloadError.cancelled {
            return
        } catch AudioDownloader.DownloadError.unauthorized {
            auth.logout()
            phase = .idle
            return
        } catch {
            // Transport / HTTP / FS failure. If we already have a cached file
            // for this track (downloaded on a prior run), use it.
            if let cached = downloader.cachedFileURL(track: track.id) {
                localURL = cached
                if case AudioDownloader.DownloadError.transport = error {
                    isOffline = true
                }
            } else {
                if case AudioDownloader.DownloadError.transport = error {
                    isOffline = true
                }
                phase = .offline
                loadError = "Couldn't download this \(track.noun) and no cached copy is available."
                return
            }
        }

        if Task.isCancelled { return }

        phase = .ready

        // Step 3: hand the file to the player.
        let resumeSeconds = Double(resumePositionMs) / 1000
        player.prepare(
            url: localURL,
            httpHeaders: [:],
            resumeAtSeconds: resumeSeconds,
            title: track.nowPlayingTitle,
            artist: track.nowPlayingArtist
        )
        // A chosen start is not what the server has.
        lastSavedPositionMs = chosenStart == nil ? resumePositionMs : -1
        if sessionState == .active {
            // Else it still has to outlast the claim, which asks the server
            // for the position again.
            chosenStart = nil
        } else if sessionState != .displaced, !replayConfirmNeeded, player.hasLoadedAudio {
            startsWhenOpened = track.id
        }

        // Persist the file extension so the snapshot reflects what's on disk.
        let ext = (localURL.lastPathComponent as NSString).pathExtension
        persistSnapshot(downloadedFileExtensionOverride: ext)

        if canControlPlayback, !player.isPlaying, let start = registerPendingStart() {
            await startIfSessionHeld(start)
        }
    }

    // MARK: - Session transitions

    /// Claim the player session for what already plays without one, started
    /// offline: it goes on, whether the claim works or not. Whoever asked says
    /// so when it fails.
    private func claimForOfflineStart() async {
        guard let client = APIClient(auth: auth) else { return }
        let signOuts = self.signOuts
        do {
            let claim = try await client.claimSession()
            guard signOuts == self.signOuts else { return }
            auth.setPlayerSessionToken(claim.session_token)
            isOffline = false
            // Its position here is the latest: the server only gets it.
            await sendQueuedProgress(client: client)
        } catch APIError.unauthorized {
            if signOuts == self.signOuts { auth.logout() }
        } catch {
        }
    }

    /// Claim the player session, from another device if one has it. The
    /// current track then starts if that was asked for (`startsOnClaim`) and
    /// not withdrawn, by a Pause or another track, before the answer.
    ///
    /// `allowingOffline`: with no network, what is on disk may play without a
    /// session. Not for a claim that is itself what was asked for.
    private func claim(allowingOffline: Bool = true) async {
        guard let client = APIClient(auth: auth) else { return }
        let fallbackState: SessionState = sessionState == .displaced ? .displaced : .inactive
        sessionState = .activating
        loadError = nil
        let signOuts = self.signOuts
        do {
            let claim = try await client.claimSession()
            // Signed out while the server answered: the token would outlive
            // the sign-in it was claimed for, and be the next one's.
            guard signOuts == self.signOuts else { return }
            auth.setPlayerSessionToken(claim.session_token)
            isOffline = false
            // To the server's position first, so that a take-over goes on from
            // where the other device left off. The session is not active until
            // then: a start or a skip would go from this app's old position,
            // and save that over the other device's. What is still to be
            // loaded reads the position itself.
            if currentTrack != nil, !startsOnClaim || player.hasLoadedAudio {
                await syncResumePositionFromServer(client: client, claimed: claim.session_token)
                // The session may be gone by now, lost to another device or to
                // sign-out, and even claimed anew: the start then waits for
                // that claim.
                guard signOuts == self.signOuts,
                      sessionState == .activating,
                      auth.playerSessionToken == claim.session_token else { return }
            }
            sessionState = .active
            startClaimedTrack()
        } catch _ where signOuts != self.signOuts {
            // Signed out while the server was asked: nothing of it is left to settle.
        } catch APIError.unauthorized {
            auth.logout()
        } catch APIError.transport(let urlError) {
            // No network: if we have the audio on disk, allow local playback
            // without claiming the server session. The user gets immediate
            // listening, and progress is queued. Nothing claims the session
            // when the network comes back while this plays: that waits for the
            // next claim (another track, a takeover, a relaunch), which also
            // sends the queue.
            if allowingOffline, let track = currentTrack,
               downloader.cachedFileURL(track: track.id) != nil {
                sessionState = .active
                isOffline = true
                startClaimedTrack()
            } else {
                claimFailed(urlError.localizedDescription, fallbackState: fallbackState)
            }
        } catch {
            claimFailed(errorMessage(error), fallbackState: fallbackState)
        }
    }

    private func claimFailed(_ message: String, fallbackState: SessionState) {
        sessionState = fallbackState
        loadError = message
        // Still what "Take over" would start. Without another device in the
        // way, Play asks anew.
        if fallbackState == .inactive { startsOnClaim = false }
    }

    /// The claim is what allows this start, so the session is not checked
    /// again. A replay gate or an unplayable file needs the user.
    private func startClaimedTrack() {
        // Here, and not with the server's position: that may not have been
        // read, and this one does not depend on it. With nothing loaded, the
        // prepare applies it.
        if player.hasLoadedAudio, let chosen = chosenStart, chosen.track == currentTrackID {
            chosenStart = nil
            resumePositionMs = chosen.positionMs
            lastSavedPositionMs = -1
            player.setResumePosition(toSeconds: Double(chosen.positionMs) / 1000)
        }
        guard startsOnClaim else { return }
        startsOnClaim = false
        if !player.hasLoadedAudio {
            // Asked for while the session was not this app's, or right after
            // launch: the download and prepare fetch the progress, and play.
            resumeFromSnapshot(expanding: false)
        } else if canControlPlayback, !player.isPlaying {
            player.togglePlayback()
        }
    }

    /// Move the current track to the server's position, right after the claim
    /// that was answered with the token `claimed`.
    private func syncResumePositionFromServer(client: APIClient, claimed: String) async {
        // What was queued while there was no session goes first.
        await sendQueuedProgress(client: client)
        guard let track = currentTrack else { return }
        do {
            let progress = try await latestProgress(track: track.id, client: client)
            // Another track was opened meanwhile: the answer is not about it.
            // Or this claim was lost, and maybe followed by another one, which
            // asks for itself: the answer is too old to go by.
            guard currentTrackID == track.id, auth.playerSessionToken == claimed else { return }
            let chosen = chosenStart?.track == track.id ? chosenStart : nil
            replayConfirmNeeded = chosen == nil && progress.completed
            let positionMs = chosen?.positionMs ?? progress.position_ms
            // A chosen start is applied by `startClaimedTrack`.
            if player.hasLoadedAudio, chosen == nil {
                player.setResumePosition(toSeconds: Double(positionMs) / 1000)
            }
            resumePositionMs = positionMs
            lastSavedPositionMs = chosen == nil ? positionMs : -1
            // What the mini bar shows while no audio is loaded.
            persistSnapshot(progressOverride: ProgressResponse(
                position_ms: positionMs,
                duration_ms: progress.duration_ms ?? snapshotDurationSeconds.map { Int($0 * 1000) },
                completed: replayConfirmNeeded,
                last_played_at: nil
            ))
        } catch APIError.unauthorized {
            auth.logout()
        } catch {
            // Transient: keep the existing prepared resume position.
        }
    }

    /// A progress write sent with `playerToken` was refused with 409. The
    /// answer is about that token: a session claimed here since is another
    /// one, and stays.
    private func handleRefusedWrite(playerToken: String) {
        if auth.playerSessionToken == playerToken {
            handleDisplacement()
        }
    }

    /// The session is another device's. What played here, or was on its way
    /// to, stops, a download included, and goes on when it is taken back.
    private func handleDisplacement() {
        let wasStarting = player.isPlaying || phase.isBusy || pendingStart != nil
            || startsWhenOpened != nil || startsOnClaim
        if auth.playerSessionToken != nil {
            auth.setPlayerSessionToken(nil)
        }
        sessionState = .displaced
        withdrawPendingStart()
        if phase.isBusy { cancelDownload() }
        if player.isPlaying { player.togglePlayback() }
        startsOnClaim = wasStarting
    }

    // MARK: - Progress / completion

    private func startProgressTimer() {
        stopProgressTimer()
        progressTask = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(nanoseconds: Self.progressSaveInterval)
                if Task.isCancelled { return }
                await self?.saveProgressIfActive()
            }
        }
    }

    private func stopProgressTimer() {
        progressTask?.cancel()
        progressTask = nil
    }

    private func saveProgressIfActive() async {
        // Skip on natural end: the isPlaying=false sink and the
        // hasFinishedPlayback=true sink both fire from the AVPlayer end
        // notification, scheduling this (completed=false) and saveCompletion
        // (completed=true) for the same row. Only the completion is wanted.
        guard sessionState == .active,
              !replayConfirmNeeded,
              !player.hasFinishedPlayback,
              !isCompletingCurrent,
              player.hasLoadedAudio,
              !player.playbackUnsupported else { return }
        let positionMs = max(0, Int(player.elapsedTime * 1000))
        let durationMs = player.hasDuration ? Int(player.duration * 1000) : nil
        _ = await saveProgress(positionMs: positionMs, durationMs: durationMs, completed: false)?.value
    }

    /// Save the current track's progress. Which track it is, its snapshot
    /// and the write's place in the order are settled on return; the write
    /// itself is the task returned, nil when there is none to send.
    @discardableResult
    private func saveProgress(positionMs: Int, durationMs: Int?, completed: Bool) -> Task<Bool, Never>? {
        guard sessionState == .active,
              let track = currentTrackID,
              !player.playbackUnsupported else { return nil }
        // Always allow the completion write through, even if the position has
        // not advanced since the last save (the natural-end tick can land on
        // the same ms as the prior periodic tick).
        if positionMs == lastSavedPositionMs && !completed { return nil }

        // Update the on-disk snapshot first so the offline UI reflects the
        // playhead even when the server write is queued.
        persistSnapshot(progressOverride: ProgressResponse(
            position_ms: positionMs,
            duration_ms: durationMs,
            completed: completed,
            last_played_at: nil
        ))
        // Not known until this one is accepted, so that going back to the
        // position of the last save meanwhile is saved too.
        lastSavedPositionMs = -1
        if track == goneTrack {
            // Shown again when a claim or a new start has cleared it.
            loadError = goneMessage
            return nil
        }

        // Without a player session token we can't write to the server. Queue
        // locally and bail; the queue flushes on the next successful claim/save.
        guard let token = auth.playerSessionToken,
              let client = APIClient(auth: auth) else {
            enqueuePendingProgress(
                track: track,
                positionMs: positionMs,
                durationMs: durationMs,
                completed: completed
            )
            return nil
        }

        let write: (track: TrackID?, number: Int) = (track, latestWrite.number + 1)
        latestWrite = write
        let signOuts = self.signOuts
        return sendInOrder { [self] in
            if latestWrite != write, latestWrite.track == track, !completed {
                return false
            }
            let sentAt = Date()
            do {
                try await client.saveProgress(
                    track: track,
                    playerToken: token,
                    positionMs: positionMs,
                    durationMs: durationMs,
                    completed: completed
                )
                discardSupersededPendingProgress(track: track, sentAt: sentAt)
                noteProgressSynced(by: client)
                if currentTrackID == track, latestWrite == write {
                    lastSavedPositionMs = positionMs
                }
                isOffline = false
                if completed { completionTick &+= 1 }
                if lastTickedTrack != track {
                    lastTickedTrack = track
                    currentTrackTick &+= 1
                }
                await flushPendingProgress(client: client, playerToken: token)
                return true
            } catch APIError.sessionDisplaced {
                handleRefusedWrite(playerToken: token)
                return false
            } catch APIError.unauthorized {
                auth.logout()
                return false
            } catch APIError.transport {
                // Signed out while the write was out: the queue was cleared, and
                // this must not come back into it.
                guard signOuts == self.signOuts else { return false }
                isOffline = true
                enqueuePendingProgress(
                    track: track,
                    positionMs: positionMs,
                    durationMs: durationMs,
                    completed: completed
                )
                return false
            } catch APIError.notFound {
                noteGone(track, by: client)
                return false
            } catch {
                // Transient non-transport: keep playing; the next tick or pause retries.
                return false
            }
        }
    }

    /// Sends progress writes one at a time and in order: the server keeps the
    /// last one that arrives, and an older one arriving late would undo a
    /// completion. Each is sent from a task of its own, so that stopping what
    /// asked for it (the periodic timer, a track swap) does not abandon a
    /// request already sent. One still waiting at sign-out is dropped.
    private func sendInOrder(_ send: @escaping @MainActor () async -> Bool) -> Task<Bool, Never> {
        let previous = lastProgressWrite
        let signOuts = self.signOuts
        let write = Task {
            _ = await previous?.value
            guard signOuts == self.signOuts else { return false }
            return await send()
        }
        lastProgressWrite = write
        return write
    }

    /// The server accepted a progress write that `client` sent, just now. A
    /// write answered after sign-out is not recorded: sign-out has cleared
    /// the time, and it would come back for the next sign-in to show. The
    /// host is compared too, because the token is the same for every sign-in
    /// with one password, on any server. That leaves signing back in to the
    /// same server by URL: see docs/known-limitations.md.
    private func noteProgressSynced(by client: APIClient) {
        guard isSignedIn(as: client) else { return }
        let now = Date()
        lastProgressSyncedAt = now
        defaults.set(now, forKey: Self.lastProgressSyncedAtKey)
    }

    private func isSignedIn(as client: APIClient) -> Bool {
        auth.token == client.bearerToken && auth.host == client.host.absoluteString
    }

    /// The server answered a write that `client` sent for `track` with 404. An
    /// answer from an earlier sign-in says nothing about this one, where the
    /// same id may be another episode.
    private func noteGone(_ track: TrackID, by client: APIClient) {
        guard currentTrackID == track, isSignedIn(as: client) else { return }
        goneTrack = track
        isOffline = false
        loadError = goneMessage
    }

    private var goneMessage: String {
        "This \(currentNoun) is no longer on the server. Your position is not saved."
    }

    private func enqueuePendingProgress(
        track: TrackID,
        positionMs: Int,
        durationMs: Int?,
        completed: Bool
    ) {
        pendingProgressStore?.append(PendingProgressEntry(
            track: track,
            positionMs: positionMs,
            durationMs: durationMs,
            completed: completed,
            recordedAt: Date()
        ))
    }

    /// A write the server accepted supersedes anything queued for the same
    /// track before it was sent: flushing that entry afterwards would move
    /// the server back to the older position, or undo a completion. An entry
    /// queued while the write was in flight stays.
    private func discardSupersededPendingProgress(track: TrackID, sentAt: Date) {
        pendingProgressStore?.remove(track: track, recordedAtOrBefore: sentAt)
    }

    /// Send what is queued, before the server is asked where to resume. Asked
    /// first, it would answer with the position it had then, playback would
    /// resume there, and the next write it accepted would drop the queued
    /// one. (When another device has played the track since, the queued
    /// position is the one that stands.)
    private func sendQueuedProgress(client: APIClient) async {
        guard let playerToken = auth.playerSessionToken, pendingProgressCount > 0 else { return }
        _ = await sendInOrder { [self] in
            await flushPendingProgress(client: client, playerToken: playerToken)
            return true
        }.value
    }

    /// Where a track was left: what the server says, unless a position is
    /// still queued here because sending it failed. The server's is then the
    /// older one, and playing from it would lose the queued one. For a track
    /// it no longer has, it answers as for one never played: the position is
    /// then the one kept here.
    private func latestProgress(track: TrackID, client: APIClient) async throws -> ProgressResponse {
        let progress = try await client.getProgress(track: track)
        if track == goneTrack, let snapshot = cachedSnapshot, snapshot.track.id == track {
            return snapshot.progress
        }
        guard let queued = pendingProgressStore?.entries.first(where: { $0.track == track }) else {
            return progress
        }
        return ProgressResponse(
            position_ms: queued.positionMs,
            duration_ms: queued.durationMs,
            completed: queued.completed,
            last_played_at: nil
        )
    }

    /// Only from within `sendInOrder`.
    private func flushPendingProgress(client: APIClient, playerToken: String) async {
        guard let store = pendingProgressStore else { return }
        let pending = store.snapshotForFlush()
        for entry in pending {
            do {
                try await client.saveProgress(
                    track: entry.track,
                    playerToken: playerToken,
                    positionMs: entry.positionMs,
                    durationMs: entry.durationMs,
                    completed: entry.completed
                )
                store.remove(track: entry.track, recordedAtOrBefore: entry.recordedAt)
                noteProgressSynced(by: client)
                if entry.completed { completionTick &+= 1 }
            } catch APIError.notFound {
                // The track is gone from the server, which will never take
                // this one. Kept, it would be sent again with every save and
                // hold back the entries behind it.
                store.remove(track: entry.track, recordedAtOrBefore: entry.recordedAt)
                noteGone(entry.track, by: client)
            } catch APIError.http(422) {
                // Nor this one: the server refuses the values.
                store.remove(track: entry.track, recordedAtOrBefore: entry.recordedAt)
            } catch {
                // Anything else may pass (no network, a session to claim
                // again): stop here, and the next save tries again.
                return
            }
        }
    }

    private func saveCompletion() async {
        // With no audio loaded, the track that ended is not the current one
        // any more: another was opened in the same moment.
        guard sessionState == .active,
              currentTrack != nil,
              player.hasLoadedAudio,
              !player.playbackUnsupported else { return }
        // No `playerSessionToken != nil` guard here: the offline-bypass branch
        // in `claim` runs the user as `.active` without a token,
        // and saveProgress already handles that case by writing the snapshot
        // and enqueueing the entry for flush-on-reconnect. Skipping completion
        // there would silently drop a natural-end save. The gate shows once
        // the completion is recorded, and keeps the next periodic tick from
        // un-completing the track; a failure while online shows the retry
        // message instead.
        _ = await saveCompletionOfCurrentTrack(
            failureMessage: "Couldn't mark this \(currentNoun) complete. Tap play to retry."
        )
    }

    // MARK: - Reset

    private func resetForLogout() {
        signOuts += 1
        stopProgressTimer()
        withdrawPendingStart()
        inflightPlayTask?.cancel()
        inflightPlayTask = nil
        downloader.cancelActive()
        try? downloader.purgeAll()
        try? snapshotStore?.clear()
        cachedSnapshot = nil
        currentAudioFormat = nil
        pendingProgressStore?.clear()
        lastProgressSyncedAt = nil
        defaults.removeObject(forKey: Self.lastProgressSyncedAtKey)
        player.stop()
        currentTrack = nil
        cachedChapters = []
        sessionState = .inactive
        loadError = nil
        replayConfirmNeeded = false
        isExpanded = false
        resumePositionMs = 0
        chosenStart = nil
        goneTrack = nil
        lastSavedPositionMs = -1
        lastTickedTrack = nil
        phase = .idle
        isOffline = false
    }

    // MARK: - Snapshot

    /// Persist the current Now Playing state to disk so the next launch (online
    /// or offline) can hydrate the mini bar before any network call. Reads from
    /// `cachedSnapshot` instead of `store.load()` to avoid a disk read on every
    /// 5-second progress save.
    private func persistSnapshot(
        progressOverride: ProgressResponse? = nil,
        downloadedFileExtensionOverride: String? = nil
    ) {
        guard let store = snapshotStore,
              let track = currentTrack else { return }
        let existing = cachedSnapshot?.track.id == track.id ? cachedSnapshot : nil
        // Nothing is written before the position is known: the next start
        // offline would take it for where the track was left.
        guard let progress = progressOverride ?? existing?.progress else { return }
        let extName = downloadedFileExtensionOverride
            ?? existing?.downloadedFileExtension
        let snapshot = PlaybackSnapshot(
            track: track,
            chapters: cachedChapters,
            progress: progress,
            downloadedFileExtension: extName,
            updatedAt: Date()
        )
        do {
            try store.save(snapshot)
            cachedSnapshot = snapshot
            currentAudioFormat = extName
        } catch {
            // Failed disk write: leave cachedSnapshot untouched so the next
            // attempt sees the same baseline (don't pretend the write landed).
        }
    }

    // MARK: - Helpers

    private func stopPlayerForTrackSwap() {
        if player.isPlaying {
            suppressNextPauseProgressSave = true
        }
        player.stop()
    }
}
