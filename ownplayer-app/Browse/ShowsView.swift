//
//  ShowsView.swift
//  ownplayer-app
//
//  Created by it3 on 5/1/26.
//

import SwiftUI

struct ShowsView: View {
    let station: String
    @ObservedObject var auth: AuthViewModel
    @State private var state: LoadState<[Show]> = .idle
    @State private var searchText = ""

    var body: some View {
        contentView
            .navigationTitle(station)
            .task { await load(quietly: true) }
            .refreshable { await load() }
            .appToolbar(auth: auth)
    }

    @ViewBuilder
    private var contentView: some View {
        switch state {
        case .idle, .loading:
            ProgressView().controlSize(.large)
        case .failed(let message):
            ErrorStateView(message: message) { Task { await load() } }
        case .loaded(let shows) where shows.isEmpty:
            EmptyStateView(message: "No shows for this station.")
        case .loaded(let shows):
            let matches = matching(shows)
            List(matches) { show in
                NavigationLink(value: detail(of: show)) {
                    HStack {
                        VStack(alignment: .leading, spacing: 2) {
                            Text(show.name)
                                .font(.body)
                            CountText(count: show.episode_count, noun: "episode")
                        }
                        Spacer()
                        FavoriteStarButton(isFavorite: show.is_favorite) {
                            toggleFavorite(show)
                        }
                    }
                }
            }
            .overlay {
                if matches.isEmpty {
                    ContentUnavailableView.search(text: query)
                }
            }
            .searchable(
                text: $searchText,
                placement: .navigationBarDrawer(displayMode: .always),
                prompt: "Find a show"
            )
        }
    }

    private var query: String {
        searchText.trimmingCharacters(in: .whitespaces)
    }

    private func matching(_ shows: [Show]) -> [Show] {
        guard !query.isEmpty else { return shows }
        return shows.filter { $0.name.localizedStandardContains(query) }
    }

    private func detail(of show: Show) -> ShowDetail {
        ShowDetail(
            id: show.id,
            station: station,
            name: show.name,
            episode_count: show.episode_count
        )
    }

    private func load(quietly: Bool = false) async {
        await loadPage(into: $state, auth: auth, quietly: quietly) { client in
            try await client.listShows(station: station).shows
        }
    }

    private func toggleFavorite(_ show: Show) {
        guard case .loaded(let shows) = state else { return }
        let wasFavorite = show.is_favorite
        let updated = shows.map { existing -> Show in
            guard existing.id == show.id else { return existing }
            return existing.updated(favorite: !wasFavorite)
        }
        state = .loaded(updated)

        Task { [showId = show.id, wasFavorite] in
            guard let client = APIClient(auth: auth) else { return }
            do {
                if wasFavorite {
                    try await client.removeFavorite(showId: showId)
                } else {
                    try await client.addFavorite(showId: showId)
                }
            } catch APIError.unauthorized {
                auth.logout()
            } catch {
                if case .loaded(let current) = state {
                    let reverted = current.map { existing -> Show in
                        guard existing.id == showId else { return existing }
                        return existing.updated(favorite: wasFavorite)
                    }
                    state = .loaded(reverted)
                }
                print("Failed to toggle favorite for show \(showId): \(error)")
            }
        }
    }
}

private extension Show {
    func updated(favorite: Bool) -> Show {
        Show(
            id: id,
            name: name,
            episode_count: episode_count,
            is_favorite: favorite
        )
    }
}

private struct FavoriteStarButton: View {
    let isFavorite: Bool
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Image(systemName: isFavorite ? "star.fill" : "star")
                .font(.body)
                .foregroundStyle(isFavorite ? Color.yellow : Color.secondary)
                .frame(width: 32, height: 32)
                .contentShape(Rectangle())
        }
        // .borderless lets the tap fall through to just the button (not the whole row),
        // which keeps the surrounding NavigationLink working for a tap on the row body.
        .buttonStyle(.borderless)
        .accessibilityLabel(isFavorite ? "Unfavorite show" : "Favorite show")
    }
}
