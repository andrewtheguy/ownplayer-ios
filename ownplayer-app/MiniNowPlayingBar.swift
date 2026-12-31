//
//  MiniNowPlayingBar.swift
//  ownplayer-app
//
//  Created by it3 on 5/1/26.
//

import SwiftUI

struct MiniNowPlayingBar: View {
    @ObservedObject var controller: PlaybackController
    @ObservedObject var player: AudioPlayerViewModel

    init(controller: PlaybackController) {
        self.controller = controller
        self.player = controller.player
    }

    var body: some View {
        VStack(spacing: 0) {
            Divider()
            progressBar
            HStack(spacing: 12) {
                metadataBlock

                if controller.isOffline {
                    offlineBadge
                }
                actionButton
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 8)
        }
        .background(.background, ignoresSafeAreaEdges: .bottom)
    }

    private var metadataBlock: some View {
        Button {
            controller.expand()
        } label: {
            VStack(alignment: .leading, spacing: 2) {
                Text(controller.currentTrack?.name ?? "")
                    .font(.subheadline.weight(.semibold))
                    .lineLimit(1)
                Text(statusText)
                    .font(.caption.monospacedDigit())
                    .foregroundStyle(statusColor)
                    .lineLimit(1)
            }
            .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityHint("Opens the full player")
    }

    private var statusColor: Color {
        if controller.loadError != nil { return .red }
        return controller.sessionState == .displaced ? .orange : .secondary
    }

    private var progressBar: some View {
        GeometryReader { proxy in
            ZStack(alignment: .leading) {
                Color.secondary.opacity(0.18)
                Rectangle()
                    .fill(Color.accentColor)
                    .frame(width: proxy.size.width * progressFraction)
            }
        }
        .frame(height: 2)
    }

    private var progressFraction: Double {
        if case .downloading(let fraction) = controller.phase {
            return min(max(fraction, 0), 1)
        }
        if player.hasDuration {
            return min(max(player.progress, 0), 1)
        }
        // Audio not loaded yet (fresh launch): show the saved snapshot position
        // so the bar isn't stuck at zero until the user taps resume.
        if let resume = controller.snapshotResumeSeconds,
           let duration = controller.snapshotDurationSeconds, duration > 0 {
            return min(max(resume / duration, 0), 1)
        }
        return 0
    }

    private var statusText: String {
        if let loadError = controller.loadError {
            return loadError
        }
        if controller.sessionState == .displaced {
            return "Playing on another device"
        }
        if controller.replayConfirmNeeded {
            return "Completed"
        }
        switch controller.phase {
        case .preparing:
            return "Preparing…"
        case .downloading(let fraction):
            return "Downloading \(Int(fraction * 100))%"
        default:
            break
        }
        if player.hasDuration {
            return "\(player.formattedTime(player.elapsedTime)) / \(player.formattedTime(player.duration))"
        }
        // Pre-load fallback: render the saved position from the snapshot.
        if let resume = controller.snapshotResumeSeconds,
           let duration = controller.snapshotDurationSeconds {
            return "\(player.formattedTime(resume)) / \(player.formattedTime(duration))"
        }
        return "--:-- / --:--"
    }

    private var offlineBadge: some View {
        HStack(spacing: 4) {
            Image(systemName: "wifi.slash")
            Text("Offline")
        }
        .font(.caption2.weight(.semibold))
        .foregroundStyle(.orange)
        .padding(.horizontal, 6)
        .padding(.vertical, 2)
        .background(Color.orange.opacity(0.12), in: Capsule())
    }

    @ViewBuilder
    private var actionButton: some View {
        if controller.phase.isBusy
            || controller.isOpeningToPlay
            || controller.isConfirmingSession
            || controller.sessionState == .activating {
            ProgressView()
                .frame(width: 44, height: 44)
        } else if controller.sessionState == .displaced {
            Button(controller.takeOverPlays ? "Play here" : "Take over") {
                controller.requestTakeOver()
            }
            .font(.caption.weight(.semibold))
            .buttonStyle(.borderedProminent)
            .tint(.orange)
            .controlSize(.small)
            .disabled(!controller.canClaimSession)
            .accessibilityHint(controller.takeOverPlays
                ? "Stops the other device and plays on this one"
                : "Stops the other device. Nothing plays until you press Play")
        } else if controller.replayConfirmNeeded {
            Button {
                controller.expand()
            } label: {
                Image(systemName: "checkmark.circle.fill")
                    .font(.title2)
                    .foregroundStyle(.green)
                    .frame(width: 44, height: 44)
            }
            .buttonStyle(.plain)
            .accessibilityLabel("Completed — open player to replay")
        } else {
            Button {
                controller.playFromMiniBar()
            } label: {
                Image(systemName: player.isPlaying ? "pause.fill" : "play.fill")
                    .font(.title2)
                    .frame(width: 44, height: 44)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .disabled(player.isLoading || player.playbackUnsupported)
            .accessibilityLabel(player.isPlaying ? "Pause" : "Play")
        }
    }
}
