//
//  BrowseSupport.swift
//  ownplayer-app
//
//  Created by it3 on 5/1/26.
//

import SwiftUI

enum LoadState<T> {
    case idle
    case loading
    case loaded(T)
    case failed(String)
}

/// Load a page's content into `state`. What is on screen stays there while it
/// is asked for again, so that coming back to a list finds it as it was left.
/// `quietly`, it also stays when the request fails.
@MainActor
func loadPage<T>(
    into state: Binding<LoadState<T>>,
    auth: AuthViewModel,
    quietly: Bool = false,
    _ request: (APIClient) async throws -> T
) async {
    guard let client = APIClient(auth: auth) else {
        state.wrappedValue = .failed("Not signed in.")
        return
    }
    if case .loaded = state.wrappedValue {} else { state.wrappedValue = .loading }
    do {
        state.wrappedValue = .loaded(try await request(client))
    } catch APIError.unauthorized {
        auth.logout()
    } catch {
        // Cancelled with the page, or by a pull that was let go.
        if Task.isCancelled { return }
        if quietly, case .loaded = state.wrappedValue { return }
        state.wrappedValue = .failed(errorMessage(error))
    }
}

struct MonthRouteKey: Hashable {
    let show: ShowDetail
    let year: Int
    let month: Int
}

struct EpisodeRouteKey: Hashable {
    let episode: Episode
    let show: ShowDetail
}

struct ShowRecentEpisodesRouteKey: Hashable {
    let showId: Int
    let fallbackName: String
    /// It was opened from the show's months, which it then does not link to.
    var isFromMonths = false
}

/// "1 show", "34 episodes".
func counted(_ count: Int, _ noun: String) -> String {
    "\(count) \(noun)\(count == 1 ? "" : "s")"
}

/// A row that leads to a number of things, and says what they are.
struct CountedRow: View {
    let title: String
    let count: Int
    let noun: String

    var body: some View {
        HStack {
            Text(title)
            Spacer()
            CountText(count: count, noun: noun)
        }
    }
}

struct CountText: View {
    let count: Int
    let noun: String

    var body: some View {
        Text(counted(count, noun))
            .font(.caption.monospacedDigit())
            .foregroundStyle(.secondary)
    }
}

/// How a track stands, in a list's row: that this device plays it, how far it
/// was left, or that it is completed. Nothing for one never played.
struct PlayStateView: View {
    let isPlayingHere: Bool
    let positionMs: Int
    let durationMs: Int?
    let completed: Bool
    let lastPlayedAt: String?

    var body: some View {
        if isPlayingHere {
            PlayingHereLabel()
        } else if completed {
            CompletedLabel(lastPlayedAt: lastPlayedAt)
        } else if positionMs > 0 {
            VStack(alignment: .leading, spacing: 4) {
                if let durationMs, durationMs > 0 {
                    ProgressView(
                        value: Double(min(positionMs, durationMs)),
                        total: Double(durationMs)
                    )
                    .progressViewStyle(.linear)
                    .frame(maxWidth: 180)
                    Text("\(formatMs(positionMs)) / \(formatMs(durationMs))")
                } else {
                    Text("Saved position \(formatMs(positionMs))")
                }
            }
            .font(.caption2.monospacedDigit())
            .foregroundStyle(.secondary)
        }
    }
}

/// "Completed", with how long ago when that is known.
struct CompletedLabel: View {
    let lastPlayedAt: String?

    var body: some View {
        let relative = lastPlayedAt.map(formatRelativeLastPlayed) ?? ""
        HStack(spacing: 4) {
            Image(systemName: "checkmark.circle.fill")
                .foregroundStyle(.green)
            Text(relative.isEmpty ? "Completed" : "Completed · \(relative)")
                .foregroundStyle(.secondary)
        }
        .font(.caption.monospacedDigit())
        .accessibilityElement(children: .combine)
    }
}

let claimFailedMessage = "Couldn't take over playback. Try again."

extension View {
    /// Else a row's separator starts at the text of a label inside it.
    func rowSeparatorAtLeadingEdge() -> some View {
        alignmentGuide(.listRowSeparatorLeading) { $0[.leading] }
    }

    /// Asks before claiming the player session for a change only its holder
    /// may make, such as marking an episode completed: it stops a device that
    /// is playing. `onAnswer` is told whether it is held then.
    func claimSessionAlert(
        isPresented: Binding<Bool>,
        playback: PlaybackController,
        onAnswer: @escaping (_ isHeld: Bool) -> Void
    ) -> some View {
        alert("Take over playback?", isPresented: isPresented) {
            Button("Take over") {
                Task { onAnswer(await playback.claimSession()) }
            }
            Button("Cancel", role: .cancel) { }
        } message: {
            Text("Only the active player can change what is saved for an episode. If another device is playing, it will stop.")
        }
    }
}

struct EmptyStateView: View {
    let message: String

    var body: some View {
        VStack {
            Text(message)
                .font(.body)
                .foregroundStyle(.secondary)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .padding()
    }
}

struct ErrorStateView: View {
    let message: String
    let retry: () -> Void

    var body: some View {
        VStack(spacing: 12) {
            Text(message)
                .font(.body)
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
            Button("Retry", action: retry)
                .buttonStyle(.bordered)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .padding()
    }
}

func formatMs(_ ms: Int) -> String {
    let totalSeconds = max(0, ms) / 1000
    let hours = totalSeconds / 3_600
    let minutes = (totalSeconds % 3_600) / 60
    let seconds = totalSeconds % 60
    if hours > 0 {
        return String(format: "%d:%02d:%02d", hours, minutes, seconds)
    }
    return String(format: "%d:%02d", minutes, seconds)
}

/// The month of that number, from 1: "December".
func monthName(_ month: Int) -> String {
    let names = DateFormatter.sharedISODate.standaloneMonthSymbols ?? []
    return names.indices.contains(month - 1) ? names[month - 1] : String(month)
}

private let timestampFormatter: ISO8601DateFormatter = {
    let f = ISO8601DateFormatter()
    f.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
    return f
}()

private let timestampFallbackFormatter: ISO8601DateFormatter = {
    let f = ISO8601DateFormatter()
    f.formatOptions = [.withInternetDateTime]
    return f
}()

private let relativeDateFormatter: RelativeDateTimeFormatter = {
    let f = RelativeDateTimeFormatter()
    f.unitsStyle = .full
    return f
}()

func parseTimestamp(_ iso: String) -> Date? {
    if let date = timestampFormatter.date(from: iso) { return date }
    return timestampFallbackFormatter.date(from: iso)
}

func formatRelativeLastPlayed(_ iso: String) -> String {
    guard let date = parseTimestamp(iso) else { return "" }
    // Also when the server's clock is a little ahead of this device's.
    if Date().timeIntervalSince(date) < 60 { return "just now" }
    return relativeDateFormatter.localizedString(for: date, relativeTo: Date())
}
