//
//  APIClient.swift
//  ownplayer-app
//
//  Created by it3 on 5/1/26.
//

import Foundation

enum APIError: Error, LocalizedError {
    case invalidHost
    case unauthorized
    case sessionDisplaced
    case notFound
    case unsupportedAPIVersion
    case upstreamFailure
    case http(Int)
    case transport(URLError)
    case decoding(DecodingError)
    case encoding(EncodingError)

    var errorDescription: String? {
        switch self {
        case .invalidHost: return "Invalid host."
        case .unauthorized: return "Session expired. Please sign in again."
        case .sessionDisplaced: return "Another device took over playback."
        case .notFound: return "Not found."
        case .unsupportedAPIVersion: return APIClient.unsupportedAPIVersionMessage
        case .upstreamFailure: return "Upstream service is unavailable."
        case .http(let code): return "Request failed (HTTP \(code))."
        case .transport(let error): return error.localizedDescription
        case .decoding: return "Could not parse server response."
        case .encoding: return "Could not encode request body."
        }
    }
}

struct APIClient {
    // The one API version this app speaks. The server serves a single version
    // and answers 400 for any other, so this moves in step with API_PREFIX in
    // ../ownplayer/crates/ownplayer-core/src/lib.rs.
    static let apiBase = "api/v1"

    static let unsupportedAPIVersionMessage =
        "This app and the server use different API versions. Update the app or the server."

    /// The URL of an API path such as `shows/stations` on `host`.
    static func apiURL(host: URL, path: String) -> URL {
        host.appendingPathComponent(apiBase).appendingPathComponent(path)
    }

    static func apiURL(host: URL, path: String, queryItems: [URLQueryItem]) -> URL? {
        guard !queryItems.isEmpty else { return apiURL(host: host, path: path) }
        var components = URLComponents(
            url: apiURL(host: host, path: path),
            resolvingAgainstBaseURL: false
        )
        components?.queryItems = queryItems
        // URLComponents leaves a plus as it is, which the server reads as a
        // space: the key of an upload may have one.
        let query = components?.percentEncodedQuery?.replacingOccurrences(of: "+", with: "%2B")
        components?.percentEncodedQuery = query
        return components?.url
    }

    let host: URL
    let token: String
    private let auth: AuthViewModel
    var session: URLSession = .shared
    var decoder: JSONDecoder = CatalogDecoder.make()

    // Authorization: Bearer <site-token> is attached to every API request,
    // including the audio stream URL consumed by AVPlayer.
    // X-Player-Session is attached only to player-session-protected endpoints
    // (validateSession, saveProgress) — never to browse, audio, or login.

    init?(auth: AuthViewModel) {
        guard
            let hostString = auth.host,
            let url = URL(string: hostString),
            let token = auth.token
        else {
            return nil
        }
        self.host = url
        self.token = token
        self.auth = auth
    }

    func status() async throws -> ServerStatus {
        try await get("status")
    }

    func listStations() async throws -> StationsResponse {
        try await get("shows/stations")
    }

    func listShows(station: String) async throws -> ShowsResponse {
        let encoded = station.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed) ?? station
        return try await get("shows/stations/\(encoded)/shows")
    }

    func listFavorites() async throws -> FavoritesResponse {
        try await get("shows/favorites")
    }

    func addFavorite(showId: Int) async throws {
        let _: EmptyResponse = try await post(
            "shows/\(showId)/favorite",
            body: Optional<Empty>.none,
            playerSessionToken: nil
        )
    }

    func removeFavorite(showId: Int) async throws {
        let _: EmptyResponse = try await delete("shows/\(showId)/favorite")
    }

    func listRecentShowEpisodes(showId: Int, limit: Int = 20) async throws -> RecentShowEpisodesResponse {
        try await get(
            "shows/\(showId)/recent-episodes",
            queryItems: [URLQueryItem(name: "limit", value: String(limit))]
        )
    }

    func listMonths(showId: Int) async throws -> MonthsResponse {
        try await get("shows/\(showId)/months")
    }

    func listEpisodes(showId: Int, year: Int, month: Int) async throws -> EpisodesResponse {
        try await get("shows/\(showId)/months/\(year)/\(month)/episodes")
    }

    func getEpisodeDetail(episodeId: Int) async throws -> EpisodeDetail {
        try await get("shows/episodes/\(episodeId)")
    }

    func getChapterSummaries(episodeId: Int) async throws -> ChapterSummariesResponse {
        try await get("shows/episodes/\(episodeId)/chapter_summaries")
    }

    func listUploads() async throws -> UploadsResponse {
        try await get("uploads")
    }

    func audioStreamURL(track: TrackID) -> URL? {
        Self.audioStreamURL(host: host, track: track)
    }

    static func audioStreamURL(host: URL, track: TrackID) -> URL? {
        switch track {
        case .episode(let id):
            return apiURL(host: host, path: "shows/episodes/\(id)/audio")
        case .upload(let key):
            return apiURL(host: host, path: "uploads/audio", queryItems: [URLQueryItem(name: "key", value: key)])
        }
    }

    /// Where a track's saved position is, for reading and writing it.
    private static func progressEndpoint(_ track: TrackID) -> (path: String, queryItems: [URLQueryItem]) {
        switch track {
        case .episode(let id):
            return ("player/episodes/\(id)/progress", [])
        case .upload(let key):
            return ("uploads/progress", [URLQueryItem(name: "key", value: key)])
        }
    }

    var authorizationHeaders: [String: String] {
        ["Authorization": "Bearer \(token)"]
    }

    var bearerToken: String { token }

    func getProgress(track: TrackID) async throws -> ProgressResponse {
        let endpoint = Self.progressEndpoint(track)
        return try await get(endpoint.path, queryItems: endpoint.queryItems)
    }

    func listRecentCompleted(limit: Int = 10) async throws -> RecentResponse {
        try await get("player/recent-completed", queryItems: [URLQueryItem(name: "limit", value: String(limit))])
    }

    func listInProgress(limit: Int = 10) async throws -> RecentResponse {
        try await get("player/in-progress", queryItems: [URLQueryItem(name: "limit", value: String(limit))])
    }

    func deleteProgress(episodeId: Int, playerToken: String) async throws {
        let _: EmptyResponse = try await delete(
            "player/episodes/\(episodeId)/progress",
            playerSessionToken: playerToken
        )
    }

    func claimSession() async throws -> ClaimResponse {
        try await post("player/session/claim", body: Optional<Empty>.none, playerSessionToken: nil)
    }

    func validateSession(playerToken: String) async throws {
        let _: EmptyResponse = try await post(
            "player/session/validate",
            body: Optional<Empty>.none,
            playerSessionToken: playerToken
        )
    }

    func saveProgress(
        track: TrackID,
        playerToken: String,
        positionMs: Int,
        durationMs: Int?,
        completed: Bool
    ) async throws {
        let endpoint = Self.progressEndpoint(track)
        let _: EmptyResponse = try await post(
            endpoint.path,
            body: ProgressRequest(
                position_ms: positionMs,
                duration_ms: durationMs,
                completed: completed
            ),
            playerSessionToken: playerToken,
            queryItems: endpoint.queryItems
        )
    }

    private struct Empty: Encodable {}
    private struct EmptyResponse: Decodable {
        init(from decoder: Decoder) throws {}
    }

    private func get<T: Decodable>(
        _ path: String,
        queryItems: [URLQueryItem] = []
    ) async throws -> T {
        let request = try makeRequest(
            path: path,
            method: "GET",
            body: Optional<Empty>.none,
            playerSessionToken: nil,
            queryItems: queryItems
        )
        return try await execute(request)
    }

    private func delete<T: Decodable>(
        _ path: String,
        playerSessionToken: String? = nil
    ) async throws -> T {
        let request = try makeRequest(
            path: path,
            method: "DELETE",
            body: Optional<Empty>.none,
            playerSessionToken: playerSessionToken
        )
        return try await execute(request)
    }

    private func post<Body: Encodable, T: Decodable>(
        _ path: String,
        body: Body?,
        playerSessionToken: String?,
        queryItems: [URLQueryItem] = []
    ) async throws -> T {
        let request = try makeRequest(
            path: path,
            method: "POST",
            body: body,
            playerSessionToken: playerSessionToken,
            queryItems: queryItems
        )
        return try await execute(request)
    }

    private func makeRequest<Body: Encodable>(
        path: String,
        method: String,
        body: Body?,
        playerSessionToken: String?,
        queryItems: [URLQueryItem] = []
    ) throws -> URLRequest {
        guard let url = Self.apiURL(host: host, path: path, queryItems: queryItems) else {
            throw APIError.invalidHost
        }
        var request = URLRequest(url: url)
        request.httpMethod = method
        request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        if let playerSessionToken {
            request.setValue(playerSessionToken, forHTTPHeaderField: "X-Player-Session")
        }
        if let body {
            request.setValue("application/json", forHTTPHeaderField: "Content-Type")
            do {
                request.httpBody = try JSONEncoder().encode(body)
            } catch let error as EncodingError {
                throw APIError.encoding(error)
            }
        }
        return request
    }

    private func execute<T: Decodable>(_ request: URLRequest) async throws -> T {
        let data: Data
        let response: URLResponse
        do {
            (data, response) = try await session.data(for: request)
        } catch let error as URLError {
            throw APIError.transport(error)
        }

        guard let http = response as? HTTPURLResponse else {
            throw APIError.http(-1)
        }

        switch http.statusCode {
        case 200:
            // EmptyResponse.init(from:) ignores its payload; the "{}" substitution feeds JSONDecoder a valid top-level value when the body is empty.
            if T.self == EmptyResponse.self || data.isEmpty {
                return try decoder.decode(T.self, from: data.isEmpty ? Data("{}".utf8) : data)
            }
            do {
                return try decoder.decode(T.self, from: data)
            } catch let error as DecodingError {
                throw APIError.decoding(error)
            }
        case 400:
            // The server uses 400 for nothing else; malformed input is 422.
            // Handled here, once, for every request: the session ends.
            auth.endSessionForUnsupportedAPIVersion()
            throw APIError.unsupportedAPIVersion
        case 401:
            throw APIError.unauthorized
        case 404:
            throw APIError.notFound
        case 409:
            throw APIError.sessionDisplaced
        case 502:
            throw APIError.upstreamFailure
        default:
            throw APIError.http(http.statusCode)
        }
    }
}
