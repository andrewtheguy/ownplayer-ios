//
//  StationsView.swift
//  ownplayer-app
//

import SwiftUI

/// The stations, the root of their tab: the way to every show.
struct StationsView: View {
    @ObservedObject var auth: AuthViewModel
    @State private var state: LoadState<[Station]> = .idle

    var body: some View {
        contentView
            .navigationTitle("Stations")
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
        case .loaded(let stations) where stations.isEmpty:
            EmptyStateView(message: "No stations indexed yet.")
        case .loaded(let stations):
            List(stations) { station in
                NavigationLink(value: station) {
                    CountedRow(title: station.id, count: station.show_count, noun: "show")
                }
            }
        }
    }

    private func load(quietly: Bool = false) async {
        await loadPage(into: $state, auth: auth, quietly: quietly) { client in
            try await client.listStations().stations
        }
    }
}
