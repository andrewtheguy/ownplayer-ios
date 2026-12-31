//
//  ContentView.swift
//  ownplayer-app
//
//  Created by it3 on 5/1/26.
//

import Combine
import SwiftUI

/// The parts of the app. Each is a root with a way of its own from there.
enum AppTab: Hashable {
    case home
    case stations
    case uploads
}

@MainActor
final class NavigationCoordinator: ObservableObject {
    @Published var tab: AppTab = .home
    @Published var homePath = NavigationPath()
    @Published var stationsPath = NavigationPath()
    @Published var uploadsPath = NavigationPath()
    /// The server has a bucket for uploads. Their tab is left out until then.
    @Published private(set) var hasUploads = false

    /// Ask the server whether it has uploads. A failure is not worth a word,
    /// and leaves what was known. Whether it answered.
    @discardableResult
    func askForUploads(auth: AuthViewModel) async -> Bool {
        guard let client = APIClient(auth: auth) else { return false }
        do {
            setHasUploads(try await client.status().uploads_enabled)
            return true
        } catch APIError.unauthorized {
            auth.logout()
        } catch {
        }
        return false
    }

    private func setHasUploads(_ hasUploads: Bool) {
        guard hasUploads != self.hasUploads else { return }
        if !hasUploads, tab == .uploads { tab = .home }
        self.hasUploads = hasUploads
    }

    /// Show what there is of a track, from the player.
    func showDetails(of track: Track) {
        switch track {
        case .episode(let episode, let show):
            // In place of the pages there, so that the way back from the
            // episode is its month, as from a card on Home.
            var path = NavigationPath()
            let calendar = Calendar(identifier: .gregorian)
            let components = calendar.dateComponents([.year, .month], from: episode.aired_on)
            if let year = components.year, let month = components.month {
                path.append(MonthRouteKey(show: show, year: year, month: month))
            }
            path.append(EpisodeRouteKey(episode: episode, show: show))
            if tab == .home {
                homePath = path
            } else {
                stationsPath = path
                tab = .stations
            }
        case .upload:
            // An upload has no page of its own. The server had uploads, even
            // when it could not be asked since the launch.
            setHasUploads(true)
            uploadsPath = NavigationPath()
            tab = .uploads
        }
    }
}

private struct AppToolbarModifier: ViewModifier {
    @ObservedObject var auth: AuthViewModel
    @EnvironmentObject var playback: PlaybackController
    @State private var confirmSignOut = false
    @State private var showStatus = false

    func body(content: Content) -> some View {
        content
            .toolbar {
                ToolbarItem(placement: .primaryAction) {
                    Menu {
                        Button {
                            showStatus = true
                        } label: {
                            Label("Status", systemImage: "info.circle")
                        }
                        Button(role: .destructive) {
                            confirmSignOut = true
                        } label: {
                            Label("Sign out", systemImage: "rectangle.portrait.and.arrow.right")
                        }
                    } label: {
                        Label("More", systemImage: "ellipsis")
                    }
                }
            }
            .sheet(isPresented: $showStatus) {
                StatusSheet(auth: auth, playback: playback)
            }
            .confirmationDialog(
                "Sign out?",
                isPresented: $confirmSignOut,
                titleVisibility: .visible
            ) {
                Button("Sign out", role: .destructive) {
                    auth.logout()
                }
                Button("Cancel", role: .cancel) { }
            } message: {
                Text("You'll need to enter the password again to sign back in.")
            }
    }
}

extension View {
    func appToolbar(auth: AuthViewModel) -> some View {
        modifier(AppToolbarModifier(auth: auth))
    }

    /// The pages every tab leads to.
    fileprivate func browseDestinations(auth: AuthViewModel) -> some View {
        navigationDestination(for: Station.self) { station in
            ShowsView(station: station.id, auth: auth)
        }
        .navigationDestination(for: ShowDetail.self) { show in
            MonthsView(show: show, auth: auth)
        }
        .navigationDestination(for: MonthRouteKey.self) { key in
            EpisodesView(show: key.show, year: key.year, month: key.month, auth: auth)
        }
        .navigationDestination(for: EpisodeRouteKey.self) { key in
            EpisodeDetailView(route: key, auth: auth)
        }
        .navigationDestination(for: ShowRecentEpisodesRouteKey.self) { key in
            ShowRecentEpisodesView(
                showId: key.showId,
                fallbackName: key.fallbackName,
                isFromMonths: key.isFromMonths,
                auth: auth
            )
        }
    }
}

struct ContentView: View {
    @ObservedObject var auth: AuthViewModel
    @ObservedObject var playback: PlaybackController
    @StateObject private var navigation = NavigationCoordinator()

    var body: some View {
        TabView(selection: $navigation.tab) {
            Tab("Home", systemImage: "house", value: AppTab.home) {
                part(path: $navigation.homePath) { HomeView(auth: auth) }
            }
            Tab("Stations", systemImage: "antenna.radiowaves.left.and.right", value: AppTab.stations) {
                part(path: $navigation.stationsPath) { StationsView(auth: auth) }
            }
            if navigation.hasUploads {
                Tab("Uploads", systemImage: "tray.full", value: AppTab.uploads) {
                    part(path: $navigation.uploadsPath) { UploadsView(auth: auth) }
                }
            }
        }
        // On an iPad the tabs can be a sidebar.
        .tabViewStyle(.sidebarAdaptable)
        // Here and not on Home, whose tasks end when another tab is shown.
        .task {
            while !Task.isCancelled, !(await navigation.askForUploads(auth: auth)) {
                try? await Task.sleep(for: .seconds(15))
            }
        }
        .environmentObject(playback)
        .environmentObject(navigation)
        .sheet(isPresented: $playback.isExpanded) {
            NowPlayingSheet(controller: playback)
                .environmentObject(navigation)
                .presentationDetents([.large])
        }
    }

    /// One tab: its pages, over the mini bar.
    private func part(
        path: Binding<NavigationPath>,
        @ViewBuilder root: () -> some View
    ) -> some View {
        VStack(spacing: 0) {
            NavigationStack(path: path) {
                root().browseDestinations(auth: auth)
            }
            if playback.currentTrack != nil {
                MiniNowPlayingBar(controller: playback)
            }
        }
    }
}

#Preview {
    let auth = AuthViewModel()
    return ContentView(auth: auth, playback: PlaybackController(auth: auth))
}
