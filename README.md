# s3player-apple

A SwiftUI iOS/macOS client for the [s3player](https://github.com/andrewtheguy/s3player) backend — a single-password-gated audio service that indexes radio show recordings stored in S3 and exposes a JSON API for browse and playback.

The native app mirrors the web frontend's UX (Stations → Shows → Year/Month → Episodes → Player) with iOS-native niceties: lock-screen Now Playing, background audio, single-active-session playback with takeover, and resume on entry.

## Requirements

- Xcode 26.x on Apple Silicon (deployment target iOS 18.4 / macOS 15.4).
- [`xcodegen`](https://github.com/yonaskolb/XcodeGen): `brew install xcodegen`.
- A reachable s3player backend (e.g. `https://s3player.local.168234.xyz` or a local `http://localhost:47653`), or one running with P2P enabled, which needs no URL (see [Sign-in](#sign-in)).
- The site password configured on that backend.
- Nothing extra for the P2P core: it is a prebuilt Rust static library that Xcode downloads from an s3player release (see [P2P core](#p2p-core)). Rust is only needed to build it yourself.

The helper scripts that wrap shared tooling (`scripts/create-archive-ios.sh`, `run-device-ios.sh`, `list-devices-ios.sh`, `serve-ipa-ota.sh`, `mac-ci.sh`) also need the sibling [`../devtools`](https://github.com/andrewtheguy/devtools) checkout, or `DEVTOOLS_DIR` pointing to it. They read this repo's values from `.devtools.conf`.

## Setup

1. **Generate the Xcode project.** `project.yml` is the source of truth; the `.xcodeproj` is generated and gitignored, so regenerate after pulling, after adding or removing source files, and after any `project.yml` change:

   ```sh
   xcodegen generate
   open s3player-app.xcodeproj
   ```

2. **Set signing.** Copy the sample and fill in your Team ID (gitignored, so it stays local and survives `xcodegen generate`):

   ```sh
   cp Developer.local.xcconfig.sample Developer.local.xcconfig
   # edit Developer.local.xcconfig and set DEVELOPMENT_TEAM = <YOUR_TEAM_ID>
   ```

   The committed `Developer.xcconfig` (wired via `configFiles` in `project.yml`) `#include?`s it, so Xcode and `xcodebuild` sign automatically. The Simulator and the Mac app also run without a team.

Find your Team ID in **Xcode → Settings → Accounts → (your account) → manage Certificates / team list**, or on [developer.apple.com](https://developer.apple.com/account) under Membership Details. If you already have an Apple-issued signing cert in your keychain, this also prints the team ID and name:

```sh
security find-certificate -a -c "Apple Development" -p \
  | while openssl x509 -noout -subject 2>/dev/null; do :; done
# subject= ... OU=<TEAM_ID>, O=<TEAM_NAME>, ...
```

## Running

Open `s3player-app.xcodeproj` and either:

- **Simulator / Mac:** select the destination, press ▶.
- **Physical iPad/iPhone:** plug the device in, select it as the destination, ▶. Personal-team dev installs expire after 7 days; re-run to refresh.

Debug and Release are separate apps that install side by side: a Debug build has its own bundle id (`…s3player-app.debug`) and a "DEV" ribbon on its icon.

Or via CLI on a paired device — build, install, and launch (signed with the team from `Developer.local.xcconfig`):

```sh
scripts/list-devices-ios.sh                 # find the IDENTIFIER column
scripts/run-device-ios.sh <IDENTIFIER>      # --build-only stops after the build
```

Or on a simulator — boot it, build, install, and launch:

```sh
xcodegen generate

SIM="iPhone 17"
xcrun simctl boot "$SIM" 2>/dev/null || true

xcodebuild \
  -project s3player-app.xcodeproj \
  -scheme s3player-app \
  -destination "platform=iOS Simulator,name=$SIM" \
  -configuration Debug \
  -derivedDataPath build/derived \
  build CODE_SIGNING_ALLOWED=NO

APP=build/derived/Build/Products/Debug-iphonesimulator/s3player-app.app
xcrun simctl install "$SIM" "$APP"
xcrun simctl launch "$SIM" "$(/usr/libexec/PlistBuddy -c 'Print CFBundleIdentifier' "$APP/Info.plist")"
open -a Simulator
```

To compile only (no install/launch), drop the last four lines and use `-destination 'generic/platform=iOS Simulator'`.

## Local CI

`ci/ci.sh` checks the working tree on a Mac (a macOS VM works: nothing in the default set needs a device or a signing key):

```sh
ci/ci.sh                # simulator, smoke, macos, unsigned
ci/ci.sh --list
ci/ci.sh device         # opt-in: signed device build
```

| Job | What it checks | Default? |
| --- | --- | --- |
| `simulator` | Debug build for the iOS Simulator (generic destination, so no particular simulator has to be installed) | Yes |
| `smoke` | Installs the simulator build, launches it and checks it is still running after 5s | Yes |
| `macos` | Unsigned Release build of the native Mac app | Yes |
| `unsigned` | Unsigned Release iOS archive: no signature or profile, the Release bundle id, and the background audio mode in `Info.plist` | Yes |
| `device` | Signed Debug device build and signature verification (needs `Developer.local.xcconfig` or `S3PLAYER_CI_TEAM`) | No |
| `core` | Builds the P2P core from the sibling `../s3player` working tree and makes the jobs named after it link that build | No |

Run `simulator` before a standalone `smoke`: smoke uses its existing build, and runs it on the `iPhone 17` simulator; set `S3PLAYER_CI_SIM` to another installed simulator name. Products live under `build/ci/`, or under `S3PLAYER_CI_BUILD_DIR` when set.

From a Linux checkout, `scripts/mac-ci.sh [jobs…]` rsyncs this working tree, the sibling `../s3player` (for the `core` job) and `../devtools` to the Mac build host and runs `ci/ci.sh` there, streaming the output back (`--sync-only` and `--shell` push without running).

### On GitHub

The **CI (Manual)** workflow (`.github/workflows/ci.yml`) runs the `simulator`, `macos` and `unsigned` jobs of the same script on a commit. It is manual only — nothing runs on push or on a pull request. Start it from the repository's Actions tab, or:

```sh
gh workflow run ci.yml                              # on main, self-hosted macvm runners
gh workflow run ci.yml --ref <branch> -f mac_runner=macos-latest
```

`mac_runner` is `macvm` by default (the self-hosted Macs, which only take this workflow's runs from `main`); pick `macos-latest` for a run from another branch or when they are down. `smoke` stays local: it leaves a booted simulator with the app installed, which a shared runner must not keep.

## Releases

Versions are `0.0.N` with build number `N`, as in the sibling repos. To release:

1. Bump `MARKETING_VERSION` and `CURRENT_PROJECT_VERSION` in `project.yml` together (`0.0.2` / `2`, and so on) and merge that to `main`.
2. Run the **Release (Manual)** workflow (`.github/workflows/release.yml`):

   ```sh
   gh workflow run release.yml                         # on main, self-hosted macvm runners
   gh workflow run release.yml -f mac_runner=macos-latest
   ```

It tags `v<MARKETING_VERSION>` from `project.yml` and stops if that tag already exists, so every release needs a bump. From `main` it publishes a release; from any other branch (`--ref <branch> -f mac_runner=macos-latest`) a prerelease. The release carries the Mac app as a signed and notarized disk image (`s3player-app-macos.dmg`), the unsigned iOS archive (`s3player-app-ios-unsigned.xcarchive.zip`), an unsigned `.ipa` and their `SHA256SUMS.txt`: what the `macos` and `unsigned` CI jobs build and check.

- **iOS:** sign the archive with your own team to install it, or build a signed `.ipa` with `scripts/create-archive-ios.sh` (see [Distribution](#distribution)).
- **macOS:** for Apple Silicon Macs. Open the disk image and drag `s3player-app.app` onto the Applications folder in it. To build it yourself instead, use `scripts/create-archive-macos.sh`.

### Signing the Mac app

`scripts/create-dmg-macos.sh` signs the app the `macos` job builds with an Apple **Developer ID** and packages it as a drag-to-Applications disk image. Both are notarized by Apple and stapled, so a downloaded copy opens without a Gatekeeper warning. The release workflow reads these secrets of the `andrewtheguy` GitHub organization, which this repository is given access to. Its first job imports the certificate and has Apple check the API key, so a missing or wrong one stops the run before anything is built:

| Secret | Value |
| --- | --- |
| `DEVELOPER_ID_CERT_P12` | base64 of the Developer ID Application identity, exported from Keychain Access as a `.p12` **with its private key** |
| `DEVELOPER_ID_CERT_PASSWORD` | the password given to that export |
| `ASC_API_KEY_P8` | base64 of the App Store Connect API key's `AuthKey_XXXX.p8` |
| `ASC_API_KEY_ID` | the key's ID, the `XXXX` of the file name |
| `ASC_API_ISSUER_ID` | the issuer UUID shown above the keys in App Store Connect |

Set each with `gh secret set <NAME> --org andrewtheguy --repos s3player-apple` (`base64 < <file> | gh secret set …` for the two files). `--repos` replaces the list of repositories that can read the secret, so name them all.

To sign on a Mac whose login keychain holds the certificate, from a desktop session (over ssh the login keychain is locked):

```sh
ci/ci.sh macos
scripts/create-dmg-macos.sh --notary-profile <PROFILE> \
  build/ci/DerivedData-macos/Build/Products/Release/s3player-app.app \
  build/s3player-app-macos.dmg
```

`--skip-notarize` signs only, and `--help` explains the notarytool profile.

## P2P core

P2P sign-in is carried by a Rust library, the crate `crates/s3player-p2p` of the sibling [s3player](https://github.com/andrewtheguy/s3player) repo, linked as a static library through the local Swift package `Packages/S3PlayerP2P`. It is built for Apple Silicon only, so the Mac app and simulator builds are arm64.

- **Pinned release (default).** The package downloads `libs3player-apple.xcframework.zip` from an s3player release, by URL and checksum. `scripts/bump-xcframework.sh [tag]` moves the pin (and `S3PLAYER_CORE_VERSION` in `project.yml`) to a release, the latest when no tag is given.
- **Local build.** To try an unreleased core, build it in the sibling checkout and generate and build with `S3PLAYER_LOCAL_XCFRAMEWORK=1`. The choice is made when the project is generated, so set it for both:

  ```sh
  (cd ../s3player && ./build-apple.sh release)
  S3PLAYER_LOCAL_XCFRAMEWORK=1 xcodegen generate
  S3PLAYER_LOCAL_XCFRAMEWORK=1 xcodebuild ...
  ```

  `ci/ci.sh core simulator smoke` does the same in one go. Regenerate without the variable to go back to the pinned release.

## Sign-in

The first screen offers two ways to reach the server, and asks for the site password either way:

- **API URL**: **Host** is the backend base URL (e.g. `https://s3player.local.168234.xyz`).
- **P2P (experimental)**: **Server endpoint ID** is the 64-character ID a server started with `s3player server --p2p` logs at startup (and `s3player p2p-keygen` prints). No URL is needed: the app finds the server by that ID over [iroh](https://www.iroh.computer) and connects to it directly when the two networks allow it, otherwise through a public relay. The ID is an address, not a secret; the password is still what signs you in.

The bearer token returned by `POST /api/v1/auth/login` is stored in `UserDefaults` and reused on subsequent launches. **Sign Out** in the home toolbar clears it.

Over P2P the API is the same one: requests go to a bridge inside the app at `http://127.0.0.1:<port>`, which carries them to the server. The Mac app also looks for the server on the local network (the system asks for local network access once); iOS allows an app that only with a special entitlement, so there the server is always found through the public address lookup.

The app's version and build number (`Version 0.0.1 (1)`) are shown at the bottom of the sign-in screen and at the end of the home list.

## Features

### Browse

- **Home (`StationsView`)** — three sections, in order, hidden when empty:
  - **Continue listening** — incomplete episodes from `GET /api/v1/player/in-progress`, with a horizontal rail of cards showing show name, date, time slot, and a position/duration progress bar.
  - **Recently played** — completed episodes from `GET /api/v1/player/recent-completed`, with a "Played" badge.
  - **Stations** — list rows linking into the per-station show list.
  - Rails refresh whenever the home screen reappears (e.g. when popping back from the player); pull-to-refresh refreshes everything.
- Drilling: `ShowsView` → `MonthsView` (year-grouped sections, months as `01`…`12`) → `EpisodesView` (rows with `yyyy-MM-dd` date + `HH:MM–HH:MM` time slot).
- Tapping an episode in `EpisodesView` opens an episode details screen first, which loads chapter data from `GET /api/v1/shows/episodes/{id}` and exposes a **Play Episode** CTA.
- Tapping a Home rail card still swaps straight into the player.

### Player

- The episode details screen calls `GET /api/v1/shows/episodes/{id}` to show chapter metadata before playback starts.
- Downloads the whole audio file from `GET /api/v1/shows/episodes/{id}/audio` (the server's stream proxy, with the bearer token) into the app's cache and plays the local copy with `AVPlayer`.
- Reads `GET /api/v1/player/episodes/{id}/progress` on entry; if not completed, auto-seeks to the saved position.
- Transport controls: `−15s` / Play-Pause / `+30s`, plus a draggable scrubber and elapsed-of-total time.
- **Chapter view**, as on the website: when the episode has chapters the scrubber covers one chapter at a time — the slider runs from that chapter's start to its end, with the chapter's title under it. ◀ / ▶ step to the neighbouring chapters without seeking (the slider dims while the playhead is elsewhere; dragging it seeks into the chapter shown), and the scrubber follows playback from one chapter to the next. **Show full timeline** / **Show chapter view** switch between this and the whole-episode scrubber. Tapping a row in the chapter list seeks to that chapter.
- **Lock screen / Control Center / AirPlay** show the same metadata and controls via `MPNowPlayingInfoCenter` + `MPRemoteCommandCenter`. `UIBackgroundModes = audio` (in `Info.plist`) lets playback continue when the app is backgrounded or the device is locked.

### Player session (single active session globally)

The backend allows exactly one active player session at a time. The app:

- Mints a session token on first explicit Play (`POST /api/v1/player/session/claim`) and stores it in `UserDefaults`.
- Sends `X-Player-Session: <token>` only on session-protected writes (`validate`, and the `progress` `POST` and `DELETE`).
- On app launch with a stored token, **blocks** the UI on a single `validate` call (8s timeout; over P2P the connection to the server is made first, outside that timeout). On 409 the token is cleared silently; on transient/timeout the user gets a **Retry** / **Clear and Continue** screen; on 401 the bearer token is invalid and the user is logged out.
- Once authenticated, a 30s heartbeat re-validates so a displacement caused by another device propagates without user interaction. On iOS it pauses while the app is in the background, where a playing app's progress writes ask the same question. When `PlaybackController` observes the token going to `nil`, it pauses and the player offers **Take Over**.
- Asks again, without waiting for the heartbeat, at the two moments a stale token would otherwise go unnoticed: when the app comes back to the front (iOS stops the heartbeat with the app), and before audio starts, whatever asked for it: Play in the app, an episode that finished loading, the lock screen or a headset, the end of an interruption. On 409 nothing plays and the player offers **Take Over**; with no answer within 5s (offline; over P2P 10s, which includes connecting) audio starts anyway and the next progress write settles it. One start waits at a time, and a Pause from the lock screen or a headset, another episode, or **Mark as completed** withdraws it. The start right after a claim is not checked again.
- With no token and no network, **Start Playback** on an episode whose audio is on disk plays it without a session and queues its progress. If the server answers while that episode is being prepared, it is left ready and **Start Playback** claims as usual. Known limit: once it plays, nothing claims the session when the network comes back; the queue is sent with the next claim (another episode, a takeover, or a relaunch).
- Periodic 5s `progress` writes during playback, plus on pause / scrubber drag-end / view exit / natural end. On iOS they are 30s apart while the app plays in the background, to let the radio sleep, with one write as the app goes there and one as it comes back; over P2P the session is quiet meanwhile, which lets its connection go between the writes. A natural end, or **Mark as completed**, sends the same `POST /api/v1/player/episodes/{id}/progress` with `completed: true`.
- A write that fails for a network reason is queued, one entry per episode. The queue is sent after the next write the server accepts, and before the server is asked where an episode resumes, so a position reached offline is the one playback resumes from. An entry the server answers with 404 (the episode is gone) or 422 is dropped; removing an episode from Continue listening drops its entry too.

## Architecture

The app is a single SwiftUI target. Its only dependency is the P2P core, a Rust static library from the sibling server repo. Its parts, by responsibility:

- **App entry** — picks the sign-in screen, the launch-time session validation screen, or the main UI from `AuthViewModel` state.
- **`AuthViewModel`** — owns the connection mode (URL or P2P), the host, the bearer token, and the player session token (all in `UserDefaults`, except the P2P host, which is the bridge's address and new at every launch) and the iroh key of a P2P sign-in (made for the sign-in attempt, kept in `UserDefaults` from when it succeeds until sign-out, so the session is the same endpoint each time it starts); starts the P2P session at launch and again after the app has sat in the background with nothing playing, where iOS suspends it; runs sign-in, the launch-time validation with its timeout and retry/clear choice, and the 30s heartbeat; ends the session on sign-out, on a 401, and on an API version mismatch.
- **`P2PCore`** — the wrapper around the Rust core's C interface: makes the key a sign-in's sessions run under, starts and stops the P2P session, whose loopback bridge is the host everything else talks to, tells it when the network changes, and reads a snapshot of its connection's paths for the status sheet. Nothing else in the app knows which transport is in use.
- **`APIClient`** — the only place that builds API URLs and attaches headers. Every URL is derived from `apiBase`; `X-Player-Session` is sent only on the session-protected calls. HTTP statuses map to typed `APIError` cases, and a 400 ends the session there, for every caller.
- **Browse views** — one view per level of Stations → Shows → Months → Episodes → Episode details, plus the home rails. Each loads its own data through `APIClient`.
- **`PlaybackController`** — one instance for the whole app. Owns the current episode, the session state machine (`inactive` / `activating` / `active` / `displaced`), the download-then-play sequence, the progress lifecycle, and the on-disk snapshot and pending-progress queue that back offline use.
- **`AudioDownloader`** — downloads an episode's file into the app's cache with the bearer token.
- **`AudioPlayerViewModel`** — the `AVPlayer` wrapper: prepare/seek/skip, time observation, and the lock-screen / Control Center metadata and remote commands.
- **Now Playing UI** — a mini bar above every screen and a full-screen sheet, both driven by `PlaybackController`.
- **Status sheet** — "Status" in the "…" menu: the app's and the server's version, when the server last accepted a progress write from this app (and how many are waiting to be sent), and the connection: the API URL, or over P2P the server's endpoint ID and the iroh connection's paths, direct or through a relay. Each of the three is a snapshot taken when the sheet opens. A button on its section takes that one again, and Refresh takes all three. Only the version's button asks the server, and over P2P it reads the paths again afterwards, since a request can open or change the connection; the other two buttons change nothing but their own section.

## API touched

All routes use `Authorization: Bearer <site-token>`. Session-protected routes additionally use `X-Player-Session: <player-token>`.

The server serves one API version at a time and answers 400 for any other. The app speaks the version in `APIClient.apiBase` (`api/v1`), builds every request URL from it, and treats a 400 from any request as an API version mismatch. A mismatch is not a temporary failure: it lasts until the app or the server is updated. So the app does not try to recover. `APIClient` ends the session on the spot, exactly like a sign-out (playback stops; the saved playback snapshot, the queued progress and the downloaded audio are cleared), and the sign-in screen says that the app and the server use different API versions. Sign in again once they match. When the server's version moves, change `apiBase` with it: the previous version stops working at once.

| Method | Path | Notes |
| --- | --- | --- |
| `POST` | `/api/v1/auth/login` | Site password → bearer token. |
| `GET` | `/api/v1/status` | The server's version, for the status sheet. |
| `GET` | `/api/v1/shows/stations` | Home stations list. |
| `GET` | `/api/v1/shows/stations/{station}/shows` | Per-station shows. |
| `GET` | `/api/v1/shows/favorites` | Favorite shows on the home screen. |
| `POST` / `DELETE` | `/api/v1/shows/{show_id}/favorite` | Add or remove a favorite. |
| `GET` | `/api/v1/shows/{show_id}/recent-episodes` | A favorite show's latest episodes. |
| `GET` | `/api/v1/shows/{show_id}/months` | Year+month buckets (years derived client-side). |
| `GET` | `/api/v1/shows/{show_id}/months/{year}/{month}/episodes` | Episodes in a month. |
| `GET` | `/api/v1/shows/episodes/{id}` | Episode details + chapter metadata for the pre-play details screen. |
| `GET` | `/api/v1/shows/episodes/{id}/chapter_summaries` | Per-chapter summaries. |
| `GET` | `/api/v1/shows/episodes/{id}/audio` | Audio file, downloaded whole before playback. |
| `GET` | `/api/v1/player/episodes/{id}/progress` | Resume offset on entry. |
| `POST` | `/api/v1/player/session/claim` | Take over the single active session. |
| `POST` | `/api/v1/player/session/validate` | Detect displacement. Session-protected. |
| `POST` | `/api/v1/player/episodes/{id}/progress` | Periodic + on pause/exit; `completed: true` on natural end or **Mark as completed**. Session-protected. |
| `DELETE` | `/api/v1/player/episodes/{id}/progress` | Remove an episode from Continue listening. Session-protected. |
| `GET` | `/api/v1/player/in-progress` | Continue-listening rail. |
| `GET` | `/api/v1/player/recent-completed` | Recently-played rail. |

## Known limitations

Rare timing cases in sign-out and progress sync that are accepted, not handled, and the limits of the experimental P2P mode, are listed in [docs/known-limitations.md](docs/known-limitations.md).

## Distribution

Create an iOS device archive and export a development `.ipa` in one step:

```sh
scripts/create-archive-ios.sh
```

The script regenerates the project (`--no-generate` skips that), writes an iOS-only archive to `./build/s3player-app-ios.xcarchive` using `-destination 'generic/platform=iOS'` and `-sdk iphoneos`, then generates a temporary `ExportOptions.plist` with `method = debugging`, the `DEVELOPMENT_TEAM` from `Developer.local.xcconfig`, and automatic signing, and exports into `./build/export`.

Use flags when you need an explicit team ID, explicit paths, or another export method:

```sh
scripts/create-archive-ios.sh <TEAM_ID> \
  --archive-path /path/to/s3player-app-ios.xcarchive \
  --export-path /path/to/output \
  --method debugging # Internal dev testing on registered devices.
```

Install on a paired device:

```sh
scripts/list-devices-ios.sh
xcrun devicectl device install app --device <IDENTIFIER> ./build/export/s3player-app.ipa
```

Or over the air, with no paired Mac: `scripts/serve-ipa-ota.sh` serves the exported `.ipa` through a temporary HTTPS tunnel and prints an `itms-services://` link and QR code to open on the phone (the signing profile must still cover the device; see `--help`).

### macOS

Use the convenience script instead of archiving from Xcode (`Product → Archive`) manually:

```sh
scripts/create-archive-macos.sh
```

This regenerates the project and writes a macOS archive to `./build/s3player-app-macos.xcarchive` using `-destination 'generic/platform=macOS'` and `-sdk macosx`. Same flags/env overrides as the iOS script (`--team-id`, `--archive-path`, `--configuration`, `--allow-provisioning-updates`, `--no-generate`).

Unlike the iOS archive, it needs no Apple Developer team. Without one (no `Developer.local.xcconfig`, no `--team-id`) the app is ad-hoc signed — Xcode's "Sign to Run Locally" — which runs on this Mac and on any other Apple Silicon Mac it is copied to. With a team it is signed with that team's development identity; `--adhoc` skips that even when a team is configured, e.g. over ssh, where the login keychain is not available.

Install the resulting `.app` into `/Applications` via Finder. Reveal it:

```sh
open ./build/s3player-app-macos.xcarchive/Products/Applications/
```

Then drag `s3player-app.app` onto `/Applications` in the Finder sidebar. If a previous version is already installed, quit it first and choose **Replace** when prompted.
