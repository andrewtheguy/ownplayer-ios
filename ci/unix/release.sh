#!/usr/bin/env bash
# What a release is and what it builds, for both ways of making one:
# scripts/publish-release.sh, on our own machines (the contract is at the top of
# ../devtools/release/publish-release.sh), and .github/workflows/release.yml.
#
#   describe      print the version and title project.yml declares
#   macos-arm64   leave the unsigned iOS archive, the unsigned .ipa and their
#                 checksums in tmp/release/
#
# Dialect: bash 3.2 (what macOS ships).
set -euo pipefail

cd "$(dirname "${BASH_SOURCE[0]}")/../.."

die() { echo "error: $*" >&2; exit 1; }

# setting NAME — the one value project.yml gives NAME.
setting() {
  local values
  values="$(sed -nE "s/^[[:space:]]*$1:[[:space:]]*\"?([^\"[:space:]]+)\"?.*/\1/p" project.yml | sort -u)"
  [ -n "$values" ] && [ "$(wc -l <<<"$values")" -eq 1 ] \
    || die "project.yml must declare exactly one $1 (found: $(paste -sd' ' - <<<"$values"))"
  echo "$values"
}
version="$(setting MARKETING_VERSION)"
build="$(setting CURRENT_PROJECT_VERSION)"
[[ $version =~ ^[0-9]+\.[0-9]+\.[0-9]+$ ]] || die "MARKETING_VERSION must be three numbers and dots, got '$version'"
[[ $build =~ ^[0-9]+$ ]] || die "CURRENT_PROJECT_VERSION must be a number, got '$build'"

case "${1:-}" in
  describe)
    # A real release on main, a prerelease from any other branch.
    kind=Prerelease
    [ "${RELEASE_BRANCH:-}" != main ] || kind=Release
    echo "version=$version"
    echo "title=$kind v$version ($build)"
    ;;

  prepare) ;; # nothing to share: there is one target

  macos-arm64)
    build_dir="${OWNPLAYER_CI_BUILD_DIR:-build/ci}"
    archive="$build_dir/ownplayer-app-ios-unsigned.xcarchive"
    app="$archive/Products/Applications/ownplayer-app.app"
    out=tmp/release
    package="$build_dir/ipa"

    # The same job CI runs: the release ships exactly what it checks (no
    # signature or profile, the Release bundle id, background audio).
    ci/ci.sh unsigned

    # The release is tagged from project.yml; the app must carry the same version.
    short="$(plutil -extract CFBundleShortVersionString raw -o - "$app/Info.plist")"
    number="$(plutil -extract CFBundleVersion raw -o - "$app/Info.plist")"
    [ "$short ($number)" = "$version ($build)" ] \
      || die "$app/Info.plist reports version $short ($number), not $version ($build)"

    rm -rf "$out" "$package"
    mkdir -p "$out" "$package/Payload"
    plain=(--norsrc --noextattr --noqtn --noacl)
    ditto "${plain[@]}" "$app" "$package/Payload/ownplayer-app.app"
    ditto -c -k --keepParent "${plain[@]}" "$package/Payload" "$out/ownplayer-app-unsigned.ipa"
    ditto -c -k --keepParent "${plain[@]}" "$archive" "$out/ownplayer-app-ios-unsigned.xcarchive.zip"

    for f in ownplayer-app-unsigned.ipa ownplayer-app-ios-unsigned.xcarchive.zip; do
      unzip -tq "$out/$f"
      names="$(unzip -Z1 "$out/$f")"
      ! grep -E '(^|/)(__MACOSX|\._)' <<<"$names" || die "$f contains unexpected macOS metadata"
    done
    (cd "$out" && shasum -a 256 ownplayer-app-unsigned.ipa ownplayer-app-ios-unsigned.xcarchive.zip > SHA256SUMS.txt)
    ;;

  *) echo "usage: $0 describe | prepare | macos-arm64" >&2; exit 2 ;;
esac
