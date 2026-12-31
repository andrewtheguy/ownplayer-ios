//
//  MonthsView.swift
//  ownplayer-app
//
//  Created by it3 on 5/1/26.
//

import SwiftUI

struct MonthsView: View {
    let show: ShowDetail
    @ObservedObject var auth: AuthViewModel
    @State private var state: LoadState<[Int: [MonthBucket]]> = .idle

    var body: some View {
        contentView
            .navigationTitle(show.name)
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
        case .loaded(let grouped) where grouped.isEmpty:
            EmptyStateView(message: "No episodes for this show yet.")
        case .loaded(let grouped):
            List {
                Section {
                    NavigationLink(value: ShowRecentEpisodesRouteKey(
                        showId: show.id,
                        fallbackName: show.name,
                        isFromMonths: true
                    )) {
                        Label("Latest episodes", systemImage: "clock")
                    }
                }
                ForEach(grouped.keys.sorted(by: <), id: \.self) { year in
                    Section(String(year)) {
                        let months = (grouped[year] ?? []).sorted { $0.month < $1.month }
                        ForEach(months, id: \.self) { bucket in
                            NavigationLink(
                                value: MonthRouteKey(show: show, year: bucket.year, month: bucket.month)
                            ) {
                                CountedRow(
                                    title: monthName(bucket.month),
                                    count: bucket.episode_count,
                                    noun: "episode"
                                )
                            }
                        }
                    }
                }
            }
        }
    }

    private func load(quietly: Bool = false) async {
        await loadPage(into: $state, auth: auth, quietly: quietly) { client in
            Dictionary(grouping: try await client.listMonths(showId: show.id).months, by: \.year)
        }
    }
}
