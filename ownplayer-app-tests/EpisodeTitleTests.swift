import Foundation
import Testing
@testable import ownplayer_app

/// An episode's own title: the server sends `title` on every episode, null
/// when it has none.
struct EpisodeTitleTests {
    private func decode<T: Decodable>(_ type: T.Type, _ json: String) throws -> T {
        try CatalogDecoder.make().decode(type, from: Data(json.utf8))
    }

    private func episode(slot: String?, title: String?) throws -> Episode {
        func json(_ value: String?) -> String { value.map { "\"\($0)\"" } ?? "null" }
        return try decode(Episode.self, """
        {"id":7,"aired_on":"2026-12-20","time_slot":\(json(slot)),"title":\(json(title)),
         "s3_key":"a/b.m4a","chapters":null}
        """)
    }

    @Test func aMonthsEpisodesHaveTheirTitles() throws {
        let response = try decode(EpisodesResponse.self, """
        {"show":{"id":1,"station":"radio5","name":"戲曲天地","episode_count":2},
         "episodes":[
          {"id":1,"aired_on":"2026-12-20","time_slot":"2000_2100","title":"帝女花選段賞析","s3_key":"a","chapters":null,
           "position_ms":0,"duration_ms":null,"completed":false,"last_played_at":null},
          {"id":2,"aired_on":"2026-12-21","time_slot":"2000_2100","title":null,"s3_key":"b","chapters":null,
           "position_ms":0,"duration_ms":null,"completed":false,"last_played_at":null}]}
        """)
        #expect(response.episodes.map(\.title) == ["帝女花選段賞析", nil])
    }

    @Test func aShowsRecentEpisodesHaveTheirTitles() throws {
        func json(_ title: String) -> String {
            """
            {"id":1,"aired_on":"2026-12-20","time_slot":null,"title":\(title),"show_id":1,"show_name":"Morning",
             "station":"radio1","position_ms":0,"duration_ms":null,"completed":false,"last_played_at":null}
            """
        }
        #expect(try decode(ShowEpisode.self, json("\"Winter solstice\"")).title == "Winter solstice")
        #expect(try decode(ShowEpisode.self, json("null")).title == nil)
    }

    @Test func theEpisodeDetailPassesItsTitleOn() throws {
        func json(_ title: String) -> String {
            """
            {"id":7,"aired_on":"2026-12-20","time_slot":"0600_0700","title":\(title),"s3_key":"a/b.m4a",
             "chapters":null,"show":{"id":1,"station":"radio1","name":"Morning","episode_count":1}}
            """
        }
        #expect(try decode(EpisodeDetail.self, json("\"Winter solstice\"")).episode.title == "Winter solstice")
        #expect(try decode(EpisodeDetail.self, json("null")).episode.title == nil)
    }

    @Test func anEpisodeOfARailPassesItsTitleOn() throws {
        func json(_ title: String) -> String {
            """
            {"id":7,"aired_on":"2026-12-20","time_slot":"0600_0700","title":\(title),"show_id":1,
             "show_name":"Morning","station":"radio1","position_ms":1000,"duration_ms":180000,
             "last_played_at":"2026-12-21T08:00:00Z"}
            """
        }
        let titled = try decode(RecentEpisode.self, json("\"Winter solstice\""))
        #expect(titled.synthesizedEpisodeAndShow().episode.title == "Winter solstice")
        let untitled = try decode(RecentEpisode.self, json("null"))
        #expect(untitled.synthesizedEpisodeAndShow().episode.title == nil)
    }

    @Test func nowPlayingEndsWithTheTitle() throws {
        #expect(try episode(slot: "0600_0700", title: "Winter solstice").nowPlayingTitle
            == "2026-12-20 · 06:00–07:00 · Winter solstice")
        #expect(try episode(slot: nil, title: "Winter solstice").nowPlayingTitle
            == "2026-12-20 · Winter solstice")
        #expect(try episode(slot: "0600_0700", title: nil).nowPlayingTitle
            == "2026-12-20 · 06:00–07:00")
        #expect(try episode(slot: nil, title: nil).nowPlayingTitle == "2026-12-20")
    }

    /// The snapshot is what the player shows after a relaunch.
    @Test func theSnapshotKeepsTheTitle() throws {
        for title in ["Winter solstice", nil] {
            let snapshot = PlaybackSnapshot(
                track: .episode(
                    try episode(slot: "0600_0700", title: title),
                    show: ShowDetail(id: 1, station: "radio1", name: "Morning", episode_count: 1)
                ),
                chapters: [],
                progress: ProgressResponse(
                    position_ms: 0, duration_ms: nil, completed: false, last_played_at: nil),
                downloadedFileExtension: nil,
                updatedAt: Date(timeIntervalSince1970: 0)
            )
            let data = try JSONEncoder().encode(snapshot)
            let restored = try JSONDecoder().decode(PlaybackSnapshot.self, from: data)
            guard case .episode(let episode, _) = restored.track else {
                Issue.record("not an episode")
                continue
            }
            #expect(episode.title == title)
        }
    }
}
