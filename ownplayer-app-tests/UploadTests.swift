import Foundation
import Testing
@testable import ownplayer_app

/// Uploads: files of the user's own, which the app lists and plays.
struct UploadTests {
    private let host = URL(string: "http://localhost:8010")!
    private let upload = Upload(
        key: "2026/12/28/153000-a.mp3", filename: "a.mp3", uploaded_at: "2026-12-28T15:30:00Z")

    private func decode<T: Decodable>(_ type: T.Type, _ json: String) throws -> T {
        try CatalogDecoder.make().decode(type, from: Data(json.utf8))
    }

    private func snapshot(of track: Track) -> PlaybackSnapshot {
        PlaybackSnapshot(
            track: track,
            chapters: [],
            progress: ProgressResponse(
                position_ms: 1000, duration_ms: 9000, completed: false, last_played_at: nil),
            downloadedFileExtension: "mp3",
            updatedAt: Date(timeIntervalSince1970: 0)
        )
    }

    @Test func theListHasWhereEachWasLeft() throws {
        let response = try decode(UploadsResponse.self, """
        {"uploads":[
          {"key":"2026/12/28/153000-a.mp3","filename":"a.mp3","uploaded_at":"2026-12-28T15:30:00Z",
           "position_ms":1000,"duration_ms":9000,"completed":false,"last_played_at":"2026-12-28T16:00:00.123456Z"},
          {"key":"2026/12/28/160000-戲曲.ogg","filename":"戲曲.ogg","uploaded_at":"2026-12-28T16:00:00Z",
           "position_ms":0,"duration_ms":null,"completed":false,"last_played_at":null}],
         "truncated":true}
        """)
        #expect(response.truncated)
        #expect(response.uploads.map(\.position_ms) == [1000, 0])
        #expect(response.uploads[0].upload == upload)
    }

    @Test func theServerSaysWhetherItTakesUploads() throws {
        let status = try decode(ServerStatus.self, """
        {"version":"0.2.1","p2p_endpoint_id":null,"uploads_enabled":true}
        """)
        #expect(status.uploads_enabled)
    }

    /// The key is a query value: a plus left as it is would be read as a space.
    @Test func aKeyIsEscapedInTheAudioURL() throws {
        let url = APIClient.audioStreamURL(host: host, track: .upload("2026/12/28/153000-a+b & c#1=戲.mp3"))
        let query = try #require(url?.query(percentEncoded: true))
        #expect(url?.path == "/api/v1/uploads/audio")
        #expect(query.contains("a%2Bb%20%26%20c%231%3D%E6%88%B2.mp3"))
        #expect(query.split(separator: "&").count == 1)
    }

    @Test func anEpisodesAudioURLHasNoQuery() {
        #expect(APIClient.audioStreamURL(host: host, track: .episode(7))?.absoluteString
            == "http://localhost:8010/api/v1/shows/episodes/7/audio")
    }

    @Test func aFileIsNamedAfterItsTrackAndNoOther() {
        let stem = AudioDownloader.fileStem(.upload(upload.key))
        #expect(AudioDownloader.fileStem(.episode(7)) == "7")
        #expect(stem.count == "upload-".count + 32)
        #expect(!stem.contains("/"))
        #expect(stem == AudioDownloader.fileStem(.upload(upload.key)))
        #expect(stem != AudioDownloader.fileStem(.upload("2026/12/28/153001-a.mp3")))
    }

    /// The snapshot is what the player shows after a relaunch.
    @Test func theSnapshotKeepsAnUpload() throws {
        let data = try JSONEncoder().encode(snapshot(of: .upload(upload)))
        let restored = try JSONDecoder().decode(PlaybackSnapshot.self, from: data)
        #expect(restored.track == .upload(upload))
        #expect(restored.track.id == .upload(upload.key))
    }

    @Test func nowPlayingShowsTheFileAndWhenItWasUploaded() {
        #expect(Track.upload(upload).nowPlayingTitle == "a.mp3")
        #expect(Track.upload(upload).nowPlayingArtist.hasPrefix("Uploaded 2026-12-2"))
    }
}
