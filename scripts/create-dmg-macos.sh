#!/usr/bin/env bash
set -euo pipefail

usage() {
  cat <<'USAGE'
Usage:
  scripts/create-dmg-macos.sh [options] APP OUTPUT.dmg
  scripts/create-dmg-macos.sh [options] --check

Signs a built Mac app (ci/ci.sh macos makes one, unsigned) with Developer ID,
has Apple notarize it, and packages it as a drag-to-Applications disk image,
signed, notarized and stapled too, so that a downloaded copy opens on any Mac
without a Gatekeeper warning. APP itself is left as it is.

Notarization credentials, one of:
  --notary-profile NAME   A notarytool keychain profile, created once with:
                            xcrun notarytool store-credentials NAME \
                              --key AuthKey_XXXX.p8 --key-id KEY_ID \
                              --issuer ISSUER_UUID
  --key PATH --key-id ID --issuer UUID
                          The App Store Connect API key itself.

Options:
  --keychain PATH         Sign with the Developer ID identity in this keychain
                          only, instead of the first one in the search list. CI
                          imports the identity into a throwaway keychain.
  --skip-notarize         Sign only. Gatekeeper still blocks a downloaded copy:
                          for testing the signed build on this Mac.
  --check                 Only check that the certificate is there and that Apple
                          accepts the notarization credentials; sign nothing.
  -h, --help              Show this help.

Requires a "Developer ID Application" certificate with its private key in the
keychain (Xcode › Settings › Accounts › Manage Certificates › +). The login
keychain is locked over ssh, so run it from a desktop session.
USAGE
}

die() { echo "error: $*" >&2; exit 1; }

CHECK=0
NOTARIZE=1
SIGNING_KEYCHAIN=""
NOTARY_PROFILE=""
NOTARY_KEY=""
NOTARY_KEY_ID=""
NOTARY_ISSUER=""
PATHS=()
while [[ $# -gt 0 ]]; do
  case "$1" in
    --notary-profile|--key|--key-id|--issuer|--keychain)
      [[ -n "${2:-}" ]] || die "$1 requires a value"
      case "$1" in
        --notary-profile) NOTARY_PROFILE="$2" ;;
        --key)            NOTARY_KEY="$2" ;;
        --key-id)         NOTARY_KEY_ID="$2" ;;
        --issuer)         NOTARY_ISSUER="$2" ;;
        --keychain)       SIGNING_KEYCHAIN="$2" ;;
      esac
      shift 2 ;;
    --skip-notarize) NOTARIZE=0; shift ;;
    --check)         CHECK=1; shift ;;
    -h|--help)       usage; exit 0 ;;
    -*)              die "unknown option: $1 (see --help)" ;;
    *)               PATHS+=("$1"); shift ;;
  esac
done

if [[ "$CHECK" -eq 1 ]]; then
  [[ ${#PATHS[@]} -eq 0 ]] || die "--check takes no paths (see --help)"
else
  [[ ${#PATHS[@]} -eq 2 ]] || die "needs the app and the disk image to write (see --help)"
  SOURCE_APP="${PATHS[0]%/}"
  OUTPUT="${PATHS[1]}"
  [[ -f "$SOURCE_APP/Contents/Info.plist" ]] || die "not a Mac app: $SOURCE_APP"
  [[ "$OUTPUT" == *.dmg ]] || die "the output must end in .dmg: $OUTPUT"
fi

NOTARY_ARGS=()
if [[ "$NOTARIZE" -eq 1 ]]; then
  if [[ -n "$NOTARY_PROFILE" ]]; then
    NOTARY_ARGS=(--keychain-profile "$NOTARY_PROFILE")
  elif [[ -n "$NOTARY_KEY" && -n "$NOTARY_KEY_ID" && -n "$NOTARY_ISSUER" ]]; then
    [[ -f "$NOTARY_KEY" ]] || die "--key file not found: $NOTARY_KEY"
    NOTARY_ARGS=(--key "$NOTARY_KEY" --key-id "$NOTARY_KEY_ID" --issuer "$NOTARY_ISSUER")
  else
    die "notarization needs --notary-profile, or --key with --key-id and --issuer (or pass --skip-notarize; see --help)"
  fi
fi

KEYCHAIN_ARGS=()
if [[ -n "$SIGNING_KEYCHAIN" ]]; then
  [[ -f "$SIGNING_KEYCHAIN" ]] || die "--keychain file not found: $SIGNING_KEYCHAIN"
  KEYCHAIN_ARGS=(--keychain "$SIGNING_KEYCHAIN")
fi
# By hash: a keychain may hold several certificates of the same name, which
# codesign refuses as ambiguous.
IDENTITIES="$(security find-identity -v -p codesigning ${SIGNING_KEYCHAIN:+"$SIGNING_KEYCHAIN"})"
SIGN_IDENTITY="$(awk '/"Developer ID Application: / && !found { print $2; found = 1 }' <<<"$IDENTITIES")"
[[ -n "$SIGN_IDENTITY" ]] || die "no 'Developer ID Application' certificate with its private key in the keychain (see --help)"
echo "signing with $(grep -m1 "$SIGN_IDENTITY" <<<"$IDENTITIES" | sed 's/^[^"]*//')"

if [[ "$NOTARIZE" -eq 1 ]]; then
  # Any authenticated request will do; this one changes nothing.
  xcrun notarytool history "${NOTARY_ARGS[@]}" >/dev/null \
    || die "Apple did not accept the notarization credentials"
  echo "Apple accepts the notarization credentials"
fi
[[ "$CHECK" -eq 0 ]] || exit 0

TEMP_DIR="$(mktemp -d)"
MOUNT="$TEMP_DIR/mount"
cleanup() {
  [[ ! -d "$MOUNT" ]] || hdiutil detach -quiet -force "$MOUNT" 2>/dev/null || true
  rm -rf "$TEMP_DIR"
}
trap cleanup EXIT

# Submit a file to Apple and wait for the verdict. `notarytool submit --wait`
# exits 0 for a rejected submission too, so the status is read from its answer,
# and a rejection prints Apple's log, which names the offending files.
notarize() {
  local file="$1" result="$TEMP_DIR/notary.plist" status id
  echo "notarizing $(basename "$file") (uploads to Apple and waits)"
  xcrun notarytool submit "$file" "${NOTARY_ARGS[@]}" --wait --output-format plist >"$result" \
    || { cat "$result" >&2; die "notarytool could not submit $file"; }
  status="$(plutil -extract status raw -o - "$result")"
  id="$(plutil -extract id raw -o - "$result")"
  echo "submission $id: $status"
  [[ "$status" == "Accepted" ]] || {
    xcrun notarytool log "$id" "${NOTARY_ARGS[@]}" >&2 || true
    die "Apple did not notarize $file"
  }
}

# A copy, without the extended attributes codesign refuses.
STAGE="$TEMP_DIR/stage"
APP="$STAGE/$(basename "$SOURCE_APP")"
mkdir "$STAGE"
ditto --norsrc --noextattr --noqtn --noacl "$SOURCE_APP" "$APP"

# The hardened runtime and a secure timestamp are what notarization asks for.
# No entitlements: the app is not sandboxed and needs no exception to the
# hardened runtime. The P2P core is linked statically, so the bundle holds one
# executable and one signature covers it.
codesign --force --options runtime --timestamp --sign "$SIGN_IDENTITY" \
  ${KEYCHAIN_ARGS[@]+"${KEYCHAIN_ARGS[@]}"} "$APP"

if [[ "$NOTARIZE" -eq 1 ]]; then
  # Before it goes into the image, so that the copy in /Applications carries its
  # own ticket and opens without asking Apple's servers.
  ditto -c -k --keepParent "$APP" "$TEMP_DIR/app.zip"
  notarize "$TEMP_DIR/app.zip"
  xcrun stapler staple "$APP"
fi

# Made in the temp dir and moved out once finished, so that a failed run never
# leaves an image that only looks like a release.
DMG="$TEMP_DIR/$(basename "$OUTPUT")"
ln -s /Applications "$STAGE/Applications"
hdiutil create -quiet -volname "$(basename "$APP" .app)" -srcfolder "$STAGE" \
  -fs HFS+ -format UDZO "$DMG"
codesign --force --timestamp --sign "$SIGN_IDENTITY" \
  ${KEYCHAIN_ARGS[@]+"${KEYCHAIN_ARGS[@]}"} "$DMG"
if [[ "$NOTARIZE" -eq 1 ]]; then
  notarize "$DMG"
  xcrun stapler staple "$DMG"
fi

# Checked as a user gets it: the image, and the app inside it.
codesign --verify --strict --verbose=2 "$DMG"
mkdir "$MOUNT"
hdiutil attach -quiet -nobrowse -readonly -mountpoint "$MOUNT" "$DMG"
MOUNTED_APP="$MOUNT/$(basename "$APP")"
codesign --verify --strict --deep --verbose=2 "$MOUNTED_APP"
if [[ "$NOTARIZE" -eq 1 ]]; then
  xcrun stapler validate "$MOUNTED_APP"
  spctl -a -t open --context context:primary-signature -vv "$DMG"
  spctl -a -t exec -vv "$MOUNTED_APP"
fi
hdiutil detach -quiet "$MOUNT"

mkdir -p "$(dirname "$OUTPUT")"
mv -f "$DMG" "$OUTPUT"
echo "wrote $OUTPUT"
