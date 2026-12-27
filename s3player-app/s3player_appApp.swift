//
//  s3player_appApp.swift
//  s3player-app
//
//  Created by it3 on 5/1/26.
//

import SwiftUI

@main
struct s3player_appApp: App {
    @StateObject private var auth: AuthViewModel
    @StateObject private var playback: PlaybackController
    @Environment(\.scenePhase) private var scenePhase

    init() {
        let auth = AuthViewModel()
        _auth = StateObject(wrappedValue: auth)
        // Owned at App scope so closing the only window on macOS does not
        // deallocate the AVPlayer and stop background audio.
        _playback = StateObject(wrappedValue: PlaybackController(auth: auth))
    }

    var body: some Scene {
        WindowGroup {
            Group {
                if auth.isAuthenticated {
                    if auth.host == nil {
                        // P2P: no bridge yet, so no host to browse.
                        P2PStartView(auth: auth)
                    } else if auth.isValidatingPlayerSession || auth.playerSessionValidationError != nil {
                        SessionValidationView(auth: auth)
                    } else {
                        ContentView(auth: auth, playback: playback)
                    }
                } else {
                    LoginView(auth: auth)
                }
            }
            .onChange(of: scenePhase) { _, phase in
                switch phase {
                case .active:
                    auth.sceneBecameActive()
                    playback.sceneChanged(inBackground: false)
                case .background:
                    auth.sceneEnteredBackground(isPlaying: playback.player.isPlaying)
                    playback.sceneChanged(inBackground: true)
                default: break
                }
            }
        }
        #if os(macOS)
        .defaultSize(width: 900, height: 900)
        #endif
    }
}

/// Shown while a signed-in P2P session's bridge comes up, which is local and
/// quick, or when it could not.
private struct P2PStartView: View {
    @ObservedObject var auth: AuthViewModel

    var body: some View {
        VStack(spacing: 20) {
            if let error = auth.p2pStartError {
                Image(systemName: "wifi.exclamationmark")
                    .font(.largeTitle)
                    .foregroundStyle(.orange)
                Text("Couldn't start P2P")
                    .font(.headline)
                Text(error)
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.center)
                VStack(spacing: 12) {
                    Button(action: auth.startP2P) {
                        Label("Retry", systemImage: "arrow.clockwise")
                            .frame(maxWidth: .infinity)
                    }
                    .buttonStyle(.borderedProminent)
                    .controlSize(.large)

                    Button(action: auth.logout) {
                        Label("Sign Out", systemImage: "rectangle.portrait.and.arrow.right")
                            .frame(maxWidth: .infinity)
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.large)
                }
                .frame(maxWidth: 320)
            } else {
                ProgressView()
                    .controlSize(.large)
                Text("Starting P2P…")
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
            }
        }
        .padding(24)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}

private struct SessionValidationView: View {
    @ObservedObject var auth: AuthViewModel

    var body: some View {
        VStack(spacing: 24) {
            if let error = auth.playerSessionValidationError {
                failureView(message: error)
            } else {
                progressView
            }
        }
        .padding(24)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private var progressView: some View {
        VStack(spacing: 16) {
            ProgressView()
                .controlSize(.large)
            Text("Restoring playback session…")
                .font(.subheadline)
                .foregroundStyle(.secondary)
        }
    }

    private func failureView(message: String) -> some View {
        VStack(spacing: 20) {
            VStack(spacing: 12) {
                Image(systemName: "wifi.exclamationmark")
                    .font(.largeTitle)
                    .foregroundStyle(.orange)
                Text("Couldn't restore your playback session")
                    .font(.headline)
                    .multilineTextAlignment(.center)
                Text(message)
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.center)
            }

            VStack(spacing: 12) {
                Button(action: auth.retryPlayerSessionValidation) {
                    Label("Retry", systemImage: "arrow.clockwise")
                        .frame(maxWidth: .infinity)
                }
                .buttonStyle(.borderedProminent)
                .controlSize(.large)
                .disabled(auth.isValidatingPlayerSession)

                Button(action: auth.clearAndContinuePlayerSession) {
                    Label("Clear and Continue", systemImage: "xmark.circle")
                        .frame(maxWidth: .infinity)
                }
                .buttonStyle(.bordered)
                .controlSize(.large)
            }
            .frame(maxWidth: 320)
        }
    }
}
