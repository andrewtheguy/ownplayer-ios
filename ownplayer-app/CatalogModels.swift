//
//  CatalogModels.swift
//  ownplayer-app
//
//  Created by it3 on 5/1/26.
//

import Foundation

struct Station: Decodable, Hashable, Identifiable {
    let id: String
    let show_count: Int
}

struct StationsResponse: Decodable {
    let stations: [Station]
}

struct Show: Decodable, Hashable, Identifiable {
    let id: Int
    let name: String
    let episode_count: Int
    let is_favorite: Bool
}

struct ShowsResponse: Decodable {
    let shows: [Show]
}

struct FavoriteShow: Decodable, Hashable, Identifiable {
    let id: Int
    let station: String
    let name: String
    let episode_count: Int
    // Backend returns a TIMESTAMPTZ string; CatalogDecoder only parses YYYY-MM-DD,
    // so keep this raw to match the RecentEpisode.last_played_at convention.
    let favorited_at: String
    let latest_aired_on: Date?
}

struct FavoritesResponse: Decodable {
    let favorites: [FavoriteShow]
}

struct ShowEpisode: Decodable, Hashable, Identifiable {
    let id: Int
    let aired_on: Date
    let time_slot: String?
    let title: String?
    let show_id: Int
    let show_name: String
    let station: String
    let position_ms: Int
    let duration_ms: Int?
    let completed: Bool
    let last_played_at: String?
}

struct RecentShowEpisodesResponse: Decodable {
    let show: ShowDetail
    let episodes: [ShowEpisode]
}

struct ShowDetail: Codable, Hashable, Identifiable {
    let id: Int
    let station: String
    let name: String
    let episode_count: Int
}

struct MonthBucket: Decodable, Hashable {
    let year: Int
    let month: Int
    let episode_count: Int
}

struct MonthsResponse: Decodable {
    let show: ShowDetail
    let months: [MonthBucket]
}

struct Chapter: Codable, Hashable {
    let title: String
    let start: Int
    let end: Int
}

struct ChapterSummary: Decodable, Hashable, Identifiable {
    let index: Int
    let content: String

    var id: Int { index }
}

struct ChapterSummariesResponse: Decodable {
    let summaries: [ChapterSummary]
}

struct Episode: Codable, Hashable, Identifiable {
    let id: Int
    let aired_on: Date
    let time_slot: String?
    let title: String?
    let s3_key: String
    let chapters: [Chapter]?
}

extension Episode {
    /// When it aired: "2026-12-20 · 06:00–07:00".
    var airedLine: String {
        [DateFormatter.sharedISODate.string(from: aired_on), formatTimeSlot(time_slot)]
            .filter { !$0.isEmpty }
            .joined(separator: " · ")
    }

    /// What the system's Now Playing shows as the title: when the episode
    /// aired, and its own title where it has one.
    var nowPlayingTitle: String {
        [airedLine, title ?? ""]
            .filter { !$0.isEmpty }
            .joined(separator: " · ")
    }
}

struct EpisodeDetail: Codable, Hashable, Identifiable {
    let id: Int
    let aired_on: Date
    let time_slot: String?
    let title: String?
    let s3_key: String
    let chapters: [Chapter]?
    let show: ShowDetail

    var episode: Episode {
        Episode(
            id: id,
            aired_on: aired_on,
            time_slot: time_slot,
            title: title,
            s3_key: s3_key,
            chapters: chapters
        )
    }
}

/// An episode as a month's list has it: with where it was left.
struct ListedEpisode: Decodable, Hashable, Identifiable {
    let id: Int
    let aired_on: Date
    let time_slot: String?
    let title: String?
    let s3_key: String
    let chapters: [Chapter]?
    let position_ms: Int
    let duration_ms: Int?
    let completed: Bool
    let last_played_at: String?

    var episode: Episode {
        Episode(
            id: id,
            aired_on: aired_on,
            time_slot: time_slot,
            title: title,
            s3_key: s3_key,
            chapters: chapters
        )
    }
}

struct EpisodesResponse: Decodable {
    let show: ShowDetail
    let episodes: [ListedEpisode]
}

/// An audio file of the user's own, kept on the server. Its key is its only
/// name there. It is added and deleted from the other clients; this app plays it.
struct Upload: Codable, Hashable {
    let key: String
    let filename: String
    // A full timestamp, which CatalogDecoder does not parse: kept as it came,
    // like RecentEpisode.last_played_at.
    let uploaded_at: String
}

extension Upload {
    /// When it was uploaded, in this device's time: "Uploaded 2026-05-01 09:30".
    var uploadedText: String {
        guard let date = parseTimestamp(uploaded_at) else { return "" }
        return "Uploaded \(DateFormatter.sharedLocalMinute.string(from: date))"
    }
}

/// An upload as the list has it: with where it was left.
struct ListedUpload: Decodable, Hashable, Identifiable {
    let key: String
    let filename: String
    let uploaded_at: String
    let position_ms: Int
    let duration_ms: Int?
    let completed: Bool
    let last_played_at: String?

    var id: String { key }

    var upload: Upload {
        Upload(key: key, filename: filename, uploaded_at: uploaded_at)
    }
}

struct UploadsResponse: Decodable {
    /// The oldest first.
    let uploads: [ListedUpload]
    /// There are more than the server lists, and the newest are missing.
    let truncated: Bool
}

/// What tells one track from another, on the server and on disk.
enum TrackID: Codable, Hashable {
    case episode(Int)
    /// An upload's key.
    case upload(String)
}

/// What is played: an episode of a show, or an upload.
enum Track: Codable, Hashable {
    case episode(Episode, show: ShowDetail)
    case upload(Upload)

    var id: TrackID {
        switch self {
        case .episode(let episode, _): return .episode(episode.id)
        case .upload(let upload): return .upload(upload.key)
        }
    }

    /// What messages call it.
    var noun: String {
        switch self {
        case .episode: return "episode"
        case .upload: return "upload"
        }
    }

    /// The show's name, or the file's.
    var name: String {
        switch self {
        case .episode(_, let show): return show.name
        case .upload(let upload): return upload.filename
        }
    }

    /// An episode's station.
    var station: String? {
        guard case .episode(_, let show) = self else { return nil }
        return show.station
    }

    /// An episode's own title, where it has one.
    var title: String? {
        guard case .episode(let episode, _) = self else { return nil }
        return episode.title
    }

    /// When it aired, or was uploaded.
    var line: String {
        switch self {
        case .episode(let episode, _): return episode.airedLine
        case .upload(let upload): return upload.uploadedText
        }
    }

    /// The chapters known without asking the server. An upload has none.
    var chapters: [Chapter] {
        switch self {
        case .episode(let episode, _): return episode.chapters ?? []
        case .upload: return []
        }
    }

    /// The two lines of the system's Now Playing.
    var nowPlayingTitle: String {
        switch self {
        case .episode(let episode, _): return episode.nowPlayingTitle
        case .upload(let upload): return upload.filename
        }
    }

    var nowPlayingArtist: String {
        switch self {
        case .episode(_, let show): return show.name
        case .upload(let upload): return upload.uploadedText
        }
    }
}

struct ClaimResponse: Decodable {
    let session_token: String
}

struct ProgressRequest: Encodable {
    let position_ms: Int
    let duration_ms: Int?
    let completed: Bool
}

/// What the server says of itself.
struct ServerStatus: Decodable {
    let version: String
    /// It has a bucket for uploads.
    let uploads_enabled: Bool
}

struct ProgressResponse: Codable, Hashable {
    let position_ms: Int
    let duration_ms: Int?
    let completed: Bool
    let last_played_at: String?
}

struct RecentEpisode: Decodable, Hashable, Identifiable {
    let id: Int
    let aired_on: Date
    let time_slot: String?
    let title: String?
    let show_id: Int
    let show_name: String
    let station: String
    let position_ms: Int
    let duration_ms: Int?
    let last_played_at: String
}

struct RecentResponse: Decodable {
    let episodes: [RecentEpisode]
}

enum CatalogDecoder {
    private static let dateFormatter: DateFormatter = {
        let formatter = DateFormatter()
        formatter.calendar = Calendar(identifier: .iso8601)
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = TimeZone(secondsFromGMT: 0)
        formatter.dateFormat = "yyyy-MM-dd"
        return formatter
    }()

    static func make() -> JSONDecoder {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .formatted(dateFormatter)
        return decoder
    }

    static func makeEncoder() -> JSONEncoder {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .formatted(dateFormatter)
        return encoder
    }
}

func formatTimeSlot(_ slot: String?) -> String {
    guard let slot, !slot.isEmpty else { return "" }
    let pattern = #"^(\d{2})(\d{2})_(\d{2})(\d{2})$"#
    guard
        let regex = try? NSRegularExpression(pattern: pattern),
        let match = regex.firstMatch(in: slot, range: NSRange(slot.startIndex..., in: slot)),
        match.numberOfRanges == 5
    else {
        return slot
    }

    func part(_ index: Int) -> String {
        guard
            let range = Range(match.range(at: index), in: slot)
        else { return "" }
        return String(slot[range])
    }

    return "\(part(1)):\(part(2))–\(part(3)):\(part(4))"
}
