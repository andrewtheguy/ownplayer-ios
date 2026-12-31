import Foundation
import Testing
@testable import ownplayer_app

/// What is downloaded and played while another device may hold the player
/// session, and once it is taken over: against a fake server, with a silent
/// file already on disk where something is to play. What the app itself has
/// stored is not touched: each test has a directory and defaults of its own.
@Suite(.serialized)
final class TakeOverTests {
    private let storage = FileManager.default.temporaryDirectory
        .appendingPathComponent("TakeOverTests-\(UUID().uuidString)", isDirectory: true)
    private let suite = "TakeOverTests"

    deinit {
        try? FileManager.default.removeItem(at: storage)
        UserDefaults.standard.removePersistentDomain(forName: suite)
    }

    private let show = ShowDetail(id: 3, station: "rthk1", name: "Morning", episode_count: 12)

    @Test func aTrackPickedWhileAnotherDevicePlaysWaitsForTheTakeOver() async throws {
        let playback = try await lostSession()
        try cacheAudio(of: 7)

        playback.play(episode(7), expanding: false)
        try await until { playback.currentTrackID == .episode(7) && playback.startsOnClaim }
        #expect(playback.sessionState == .displaced)
        #expect(playback.phase == .idle)
        #expect(playback.takeOverPlays)
        #expect(!playback.isPlayingHere(.episode(7)))
        #expect(FakeServer.requests.filter { $0.contains("/7/") }.isEmpty)

        #expect(playback.canClaimSession)
        playback.requestTakeOver()
        try await until { playback.player.isPlaying }
        #expect(playback.isPlayingHere(.episode(7)))
        #expect(!playback.startsOnClaim)
    }

    @Test func whatWasPlayingGoesOnFromTheOtherDevicesPosition() async throws {
        let playback = try await playing(7)
        FakeServer.positionMs = 20_000

        playback.auth.setPlayerSessionToken(nil)
        #expect(playback.sessionState == .displaced)
        #expect(!playback.player.isPlaying)
        #expect(playback.takeOverPlays)

        #expect(playback.canClaimSession)
        playback.requestTakeOver()
        try await until { playback.player.isPlaying }
        #expect(playback.player.elapsedTime >= 20)
    }

    @Test func whatWasPausedStaysSilentAndMovesToTheOtherDevicesPosition() async throws {
        let playback = try await playing(7)
        playback.togglePlayback()
        #expect(!playback.player.isPlaying)
        FakeServer.positionMs = 20_000

        playback.auth.setPlayerSessionToken(nil)
        #expect(!playback.takeOverPlays)

        #expect(playback.canClaimSession)
        playback.requestTakeOver()
        try await until { playback.sessionState == .active }
        #expect(playback.player.elapsedTime == 20)
        #expect(playback.snapshotResumeSeconds == 20)
        try await Task.sleep(for: .milliseconds(500))
        #expect(!playback.player.isPlaying)
    }

    @Test func aPauseWithdrawsWhatTheTakeOverWouldStart() async throws {
        let playback = try await playing(7)
        playback.auth.setPlayerSessionToken(nil)
        #expect(playback.takeOverPlays)

        playback.player.onPauseWhilePaused()
        #expect(!playback.takeOverPlays)
    }

    @Test func theServerIsAskedForTheSessionBeforeADownload() async throws {
        let playback = try await playing(7)
        // Another device takes over, which this one has not heard of.
        FakeServer.holdsSession = false

        playback.play(episode(8), expanding: false)
        try await until { playback.sessionState == .displaced }
        try await until { playback.phase == .idle }
        #expect(playback.currentTrackID == .episode(8))
        #expect(playback.takeOverPlays)
        #expect(!playback.isOffline)
        #expect(playback.loadError == nil)
    }

    @Test func claimingForAChangePlaysNothing() async throws {
        let playback = try await playing(7)
        playback.auth.setPlayerSessionToken(nil)

        #expect(await playback.claimSession())
        #expect(playback.sessionState == .active)
        #expect(!playback.player.isPlaying)
    }

    @Test func aChosenChapterIsPlayedWhenThePositionCannotBeRead() async throws {
        let playback = try await playing(7)
        playback.auth.setPlayerSessionToken(nil)
        playback.playChapter(Chapter(title: "", start: 30_000, end: 60_000), of: episode(7))
        try await until { playback.isExpanded }
        FakeServer.failsProgress = true

        #expect(playback.canClaimSession)
        playback.requestTakeOver()
        try await until { playback.player.isPlaying }
        #expect(playback.player.elapsedTime >= 30)
    }

    @Test func aChosenChapterIsPlayedWithNoNetwork() async throws {
        let playback = try await playing(7)
        playback.auth.setPlayerSessionToken(nil)
        playback.playChapter(Chapter(title: "", start: 30_000, end: 60_000), of: episode(7))
        try await until { playback.isExpanded }
        FakeServer.isUnreachable = true

        #expect(playback.canClaimSession)
        playback.requestTakeOver()
        try await until { playback.player.isPlaying }
        #expect(playback.isOffline)
        #expect(playback.player.elapsedTime >= 30)
    }

    @Test func aLateAnswerToALostClaimMovesNothing() async throws {
        let playback = try await playing(7)
        playback.togglePlayback()
        playback.auth.setPlayerSessionToken(nil)

        // The first take-over is lost while it waits for the position.
        FakeServer.positionMs = 10_000
        FakeServer.progressDelay = 1.5
        let asked = FakeServer.positionsAsked
        playback.requestTakeOver()
        try await until { FakeServer.positionsAsked > asked }
        playback.auth.setPlayerSessionToken(nil)
        #expect(playback.sessionState == .displaced)

        // The second one has its answer before that.
        FakeServer.positionMs = 40_000
        FakeServer.progressDelay = 0
        playback.requestTakeOver()
        try await until { playback.sessionState == .active }
        #expect(playback.player.elapsedTime == 40)

        try await Task.sleep(for: .seconds(2))
        #expect(playback.player.elapsedTime == 40)
        #expect(playback.snapshotResumeSeconds == 40)
    }

    // MARK: - Set-up

    /// A launch that finds its stored session taken by another device.
    private func lostSession() async throws -> PlaybackController {
        let playback = try signedIn(holdsSession: false)
        try await until { playback.sessionState == .displaced }
        #expect(!playback.takeOverPlays)
        return playback
    }

    private func playing(_ id: Int) async throws -> PlaybackController {
        let playback = try signedIn(holdsSession: true)
        try await until { !playback.auth.isValidatingPlayerSession }
        try cacheAudio(of: id)
        playback.play(episode(id), expanding: false)
        // Opened too: a take-over is not offered before (`canClaimSession`).
        try await until { playback.player.isPlaying && playback.canClaimSession }
        return playback
    }

    private func signedIn(holdsSession: Bool) throws -> PlaybackController {
        FakeServer.start(holdsSession: holdsSession)
        try FileManager.default.createDirectory(at: storage, withIntermediateDirectories: true)
        let defaults = try #require(UserDefaults(suiteName: suite))
        defaults.removePersistentDomain(forName: suite)
        defaults.set("url", forKey: "auth.mode")
        defaults.set("http://fake.invalid", forKey: "auth.host")
        defaults.set("token", forKey: "auth.token")
        defaults.set("stored", forKey: "auth.playerSessionToken")
        return PlaybackController(auth: AuthViewModel(defaults: defaults), storage: storage, defaults: defaults)
    }

    private func episode(_ id: Int) -> Track {
        .episode(
            Episode(id: id, aired_on: Date(timeIntervalSince1970: 0), time_slot: nil, title: nil, s3_key: "", chapters: nil),
            show: show
        )
    }

    /// A minute of silence, as if it had been downloaded: 8 kHz, 8 bits, mono.
    private func cacheAudio(of id: Int) throws {
        func little<T: FixedWidthInteger>(_ value: T) -> Data {
            withUnsafeBytes(of: value.littleEndian) { Data($0) }
        }
        let samples = Data(repeating: 128, count: 60 * 8_000)
        var wav = Data("RIFF".utf8) + little(UInt32(36 + samples.count)) + Data("WAVEfmt ".utf8)
        wav += little(UInt32(16)) + little(UInt16(1)) + little(UInt16(1))
        wav += little(UInt32(8_000)) + little(UInt32(8_000)) + little(UInt16(1)) + little(UInt16(8))
        wav += Data("data".utf8) + little(UInt32(samples.count)) + samples
        let name = AudioDownloader.fileStem(.episode(id)) + ".wav"
        try wav.write(to: AudioDownloader(storage: storage).cacheDirectoryURL().appendingPathComponent(name))
    }

    private func until(_ condition: () -> Bool) async throws {
        for _ in 0..<200 {
            if condition() { return }
            try await Task.sleep(for: .milliseconds(50))
        }
        Issue.record("It did not happen within 10 seconds")
        throw CancellationError()
    }
}

/// Answers `URLSession.shared` for fake.invalid.
private final class FakeServer: URLProtocol, @unchecked Sendable {
    private nonisolated static let lock = NSLock()
    private nonisolated(unsafe) static var _holdsSession = true
    private nonisolated(unsafe) static var _positionMs = 0
    private nonisolated(unsafe) static var _requests: [String] = []
    private nonisolated(unsafe) static var _claims = 0
    private nonisolated(unsafe) static var _failsProgress = false
    private nonisolated(unsafe) static var _isUnreachable = false
    private nonisolated(unsafe) static var _progressDelay: TimeInterval = 0

    /// Whether the token the app has is the one that counts.
    nonisolated static var holdsSession: Bool {
        get { lock.withLock { _holdsSession } }
        set { lock.withLock { _holdsSession = newValue } }
    }
    nonisolated static var positionMs: Int {
        get { lock.withLock { _positionMs } }
        set { lock.withLock { _positionMs = newValue } }
    }
    /// A saved position is answered for with a server error.
    nonisolated static var failsProgress: Bool {
        get { lock.withLock { _failsProgress } }
        set { lock.withLock { _failsProgress = newValue } }
    }
    nonisolated static var isUnreachable: Bool {
        get { lock.withLock { _isUnreachable } }
        set { lock.withLock { _isUnreachable = newValue } }
    }
    /// How long a saved position, as it is when asked for, takes to arrive.
    nonisolated static var progressDelay: TimeInterval {
        get { lock.withLock { _progressDelay } }
        set { lock.withLock { _progressDelay = newValue } }
    }
    nonisolated static var positionsAsked: Int {
        requests.filter { $0.hasPrefix("GET") && $0.hasSuffix("/progress") }.count
    }
    nonisolated static var requests: [String] { lock.withLock { _requests } }

    static func start(holdsSession: Bool) {
        URLProtocol.registerClass(FakeServer.self)
        lock.withLock {
            _holdsSession = holdsSession
            _positionMs = 0
            _requests = []
            _failsProgress = false
            _isUnreachable = false
            _progressDelay = 0
        }
    }

    nonisolated override class func canInit(with request: URLRequest) -> Bool {
        request.url?.host() == "fake.invalid"
    }

    nonisolated override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

    nonisolated override func startLoading() {
        guard let url = request.url else { return }
        let path = url.path()
        Self.lock.withLock { Self._requests.append("\(request.httpMethod ?? "") \(path)") }
        if Self.isUnreachable {
            client?.urlProtocol(self, didFailWithError: URLError(.notConnectedToInternet))
            return
        }
        var delay: TimeInterval = 0
        var status = 200
        var body = "{}"
        if path.hasSuffix("/session/claim") {
            Self.holdsSession = true
            let claim = Self.lock.withLock { Self._claims += 1; return Self._claims }
            body = #"{"session_token":"claimed-\#(claim)"}"#
        } else if request.value(forHTTPHeaderField: "X-Player-Session") != nil {
            status = Self.holdsSession ? 200 : 409
        } else if path.hasSuffix("/progress") {
            delay = Self.progressDelay
            if Self.failsProgress { status = 500 }
            body = #"{"position_ms":\#(Self.positionMs),"duration_ms":60000,"completed":false,"last_played_at":null}"#
        }
        let response = HTTPURLResponse(url: url, statusCode: status, httpVersion: nil, headerFields: nil)!
        let data = Data(body.utf8)
        let answer: @Sendable () -> Void = { [self] in
            client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
            client?.urlProtocol(self, didLoad: data)
            client?.urlProtocolDidFinishLoading(self)
        }
        if delay > 0 {
            DispatchQueue.global().asyncAfter(deadline: .now() + delay, execute: answer)
        } else {
            answer()
        }
    }

    nonisolated override func stopLoading() {}
}
