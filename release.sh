#!/bin/zsh
# Builds a signed Vitro.app and Vitro-<version>.dmg for distribution in .build/dist; with --notarize Apple notarizes both.
#   ./release.sh                  build and sign with Developer ID (hardened runtime), then check the signature
#   ./release.sh --notarize       also notarize and staple the app and the disk image
#   ./release.sh --prebuilt <app> sign <app> (run.sh's bundle, built elsewhere: CI builds on one machine, signs on another)
#
# Signing: VITRO_SIGN_IDENTITY (a SHA-1 hash or name from `security find-identity -v -p codesigning`); otherwise the
# last Developer ID Application identity in the keychain.
# Notarizing: VITRO_NOTARY_PROFILE, a notarytool keychain profile (default vitro-notary, made once with
# `xcrun notarytool store-credentials vitro-notary --key AuthKey_….p8 --key-id … --issuer …`); or, in CI,
# NOTARY_KEY_PATH, NOTARY_KEY_ID and NOTARY_ISSUER.
set -euo pipefail
cd "$(dirname "$0")"
NOTARIZE=0
PREBUILT=""
while [ $# -gt 0 ]; do
  case "$1" in
    --notarize) NOTARIZE=1 ;;
    --prebuilt) PREBUILT="${2:?release.sh: --prebuilt needs the app}"; shift ;;
    *) echo "release.sh: unknown option $1" >&2; exit 2 ;;
  esac
  shift
done

IDENTITY="${VITRO_SIGN_IDENTITY:-$(security find-identity -v -p codesigning | awk '/"Developer ID Application/ { h = $2 } END { print h }')}"
[ -n "$IDENTITY" ] || { echo "release.sh: no Developer ID Application identity in the keychain" >&2; exit 1; }
VERSION=$(/usr/libexec/PlistBuddy -c 'Print :CFBundleShortVersionString' Resources/Info.plist)
BUILD=$(/usr/libexec/PlistBuddy -c 'Print :CFBundleVersion' Resources/Info.plist)
echo "Vitro $VERSION ($BUILD), signing with $IDENTITY"

# The bundle, as run.sh makes it (ad hoc signed), copied out so the development bundle stays as it is.
if [ -z "$PREBUILT" ]; then
  ./run.sh --build-only >/dev/null
  PREBUILT=.build/Vitro.app
fi
[ -x "$PREBUILT/Contents/Helpers/vitro-simglass" ] || { echo "release.sh: no iOS glass helper in $PREBUILT" >&2; exit 1; }
DIST=.build/dist
APP="$DIST/Vitro.app"
rm -rf "$DIST"
mkdir -p "$DIST"
ditto "$PREBUILT" "$APP"

# The two iOS-simulator files go in as an archive, not as code: the notary service issues no ticket for them, and
# Gatekeeper then rejects the whole app as unnotarized (measured 2026-12-09). Vitro unpacks them into Caches on first
# use (SimGlassClient.simulatorDirectory); they keep run.sh's ad hoc signatures and run without the hardened runtime,
# which would ignore the DYLD_ variables host.m starts the helper with.
SIM="$DIST/simglass"
mkdir -p "$SIM"
mv "$APP/Contents/Helpers/vitro-simglass" "$APP/Contents/Helpers/vitro-simglass-shim.dylib" "$SIM/"
ditto -c -k --norsrc --noextattr "$SIM" "$APP/Contents/Resources/SimGlass.zip"
rm -rf "$SIM"

# Inside out: the macOS host, then the app. No entitlements.
sign() { codesign --force --sign "$IDENTITY" --options runtime --timestamp "$@"; }
sign "$APP/Contents/Helpers/vitro-simglass-host"
sign "$APP"
codesign --verify --deep --strict --verbose=1 "$APP"

if [ $NOTARIZE = 1 ]; then
  if [ -n "${NOTARY_KEY_PATH:-}" ]; then
    CRED=(--key "$NOTARY_KEY_PATH" --key-id "$NOTARY_KEY_ID" --issuer "$NOTARY_ISSUER")
  else
    CRED=(--keychain-profile "${VITRO_NOTARY_PROFILE:-vitro-notary}")
  fi
  ditto -c -k --keepParent "$APP" "$DIST/Vitro.zip"
  xcrun notarytool submit "$DIST/Vitro.zip" "${CRED[@]}" --wait
  rm "$DIST/Vitro.zip"
  xcrun stapler staple "$APP"
  spctl --assess --type execute --verbose=2 "$APP"
fi

# The disk image: the app and an Applications link over Resources/DMG/background.tiff (Resources/DMG/settings.py),
# signed, and with --notarize notarized and stapled too (the app inside already has its own ticket).
DMGBUILD="${DMGBUILD:-$( [ -x .build/venv/bin/dmgbuild ] && echo .build/venv/bin/dmgbuild || command -v dmgbuild || true )}"
[ -n "$DMGBUILD" ] || { echo "release.sh: dmgbuild is missing (python3 -m venv .build/venv && .build/venv/bin/pip install dmgbuild)" >&2; exit 1; }
DMG="$DIST/Vitro-$VERSION.dmg"
"$DMGBUILD" -s Resources/DMG/settings.py -D app="$APP" -D background=Resources/DMG/background.tiff Vitro "$DMG" >/dev/null
codesign --force --sign "$IDENTITY" --timestamp "$DMG"
if [ $NOTARIZE = 1 ]; then
  xcrun notarytool submit "$DMG" "${CRED[@]}" --wait
  xcrun stapler staple "$DMG"
  spctl --assess --type open --context context:primary-signature --verbose=2 "$DMG"
fi
echo "$PWD/$APP"
echo "$PWD/$DMG"
