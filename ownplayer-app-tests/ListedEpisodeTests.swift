import Foundation
import Testing
@testable import ownplayer_app

/// A month's episodes, each with where it was left.
struct ListedEpisodeTests {
    @Test func theListHasWhereEachWasLeft() throws {
        let response = try CatalogDecoder.make().decode(EpisodesResponse.self, from: Data("""
        {"show":{"id":1,"station":"rthk-radio1","name":"Morning","episode_count":2},
         "episodes":[
          {"id":7,"aired_on":"2026-12-20","time_slot":"0600_0700","title":"Winter","s3_key":"a.m4a",
           "chapters":[{"title":"Opening","start":0,"end":60000}],
           "position_ms":60000,"duration_ms":180000,"completed":false,"last_played_at":"2026-12-21T08:00:00.123456Z"},
          {"id":8,"aired_on":"2026-12-21","time_slot":null,"title":null,"s3_key":"b.m4a","chapters":null,
           "position_ms":0,"duration_ms":null,"completed":false,"last_played_at":null}]}
        """.utf8))
        #expect(response.episodes.map(\.position_ms) == [60000, 0])
        #expect(response.episodes.map(\.duration_ms) == [180000, nil])
        #expect(response.episodes[0].episode.id == 7)
        #expect(response.episodes[0].episode.title == "Winter")
        #expect(response.episodes[0].episode.chapters?.count == 1)
    }

    @Test func monthsAreNamed() {
        #expect(monthName(1) == "January")
        #expect(monthName(12) == "December")
        #expect(monthName(0) == "0")
        #expect(monthName(13) == "13")
    }

    @Test func countsSayWhatTheyCount() {
        #expect(counted(1, "show") == "1 show")
        #expect(counted(34, "episode") == "34 episodes")
        #expect(counted(0, "episode") == "0 episodes")
    }
}
