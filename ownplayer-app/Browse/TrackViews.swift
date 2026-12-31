//
//  TrackViews.swift
//  ownplayer-app
//
//  What more than one screen shows of a track. One part each, so that the
//  screens cannot drift apart.
//

import SwiftUI

/// Marks what this device plays, wherever the track is shown
/// (`PlaybackController.isPlayingHere`).
struct PlayingHereLabel: View {
    var body: some View {
        // Not a Label: a list spaces those as its own rows' icons.
        HStack(spacing: 5) {
            Image(systemName: "waveform")
                .accessibilityHidden(true)
            Text("Playing here")
        }
        .font(.caption.weight(.semibold))
        .foregroundStyle(.tint)
        .padding(.horizontal, 8)
        .padding(.vertical, 4)
        .background(Color.accentColor.opacity(0.15), in: Capsule())
    }
}

/// What a track is, on an episode's page and in the player: where it is from,
/// its name, its own title, when it aired or was uploaded, and how it stands.
struct TrackHeader: View {
    let track: Track
    let isPlayingHere: Bool
    /// The audio file's, once it is known.
    let format: String?
    let isCompleted: Bool
    var lastPlayedAt: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            if let station = track.station {
                Text(station.uppercased())
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(.secondary)
            }
            Text(track.name)
                .font(.title2.bold())
                .fixedSize(horizontal: false, vertical: true)
            if let title = track.title {
                Text(title)
                    .font(.headline)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Text(track.line)
                .font(.subheadline.monospacedDigit())
                .foregroundStyle(.secondary)
            if isPlayingHere || isCompleted || hasFormat {
                HStack(spacing: 8) {
                    if isPlayingHere {
                        PlayingHereLabel()
                    }
                    if let format, hasFormat {
                        Text(format.uppercased())
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(.secondary)
                            .padding(.horizontal, 8)
                            .padding(.vertical, 4)
                            .background(Color.secondary.opacity(0.15), in: Capsule())
                            .accessibilityLabel("Audio format \(format.uppercased())")
                    }
                    if isCompleted {
                        CompletedLabel(lastPlayedAt: lastPlayedAt)
                    }
                }
                .padding(.top, 4)
            }
        }
    }

    private var hasFormat: Bool { format?.isEmpty == false }
}

/// One chapter's summary, folded until it is asked for.
struct ChapterSummaryRow: View {
    let summary: ChapterSummary
    @Binding var expanded: Set<Int>

    private var isOpen: Bool { expanded.contains(summary.index) }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Button {
                if isOpen { expanded.remove(summary.index) }
                else { expanded.insert(summary.index) }
            } label: {
                HStack(spacing: 12) {
                    Text(String(format: "Chapter %02d", summary.index))
                        .font(.subheadline.weight(.medium))
                        .frame(maxWidth: .infinity, alignment: .leading)
                    Image(systemName: isOpen ? "chevron.down" : "chevron.right")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(.secondary)
                }
                .padding(.vertical, 4)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityHint(isOpen ? "Collapse summary" : "Expand summary")

            if isOpen {
                Text(summary.content)
                    .font(.subheadline)
                    .textSelection(.enabled)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }
}
