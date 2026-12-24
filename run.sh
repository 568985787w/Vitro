#!/bin/sh
# Builds Vitro (release), wraps it in an .app bundle and opens it.
#   ./run.sh                       build and open
#   ./run.sh --selftest            extra arguments go to the app (output in $TMPDIR/vitro.log)
#   ./run.sh --build-only          only build the bundle
#   .build/vitro help              the command line (the bundle's Contents/Resources/vitro)
set -e
cd "$(dirname "$0")"
swift build -c release
BIN="$(swift build -c release --show-bin-path)/Vitro"
APP=".build/Vitro.app"
mkdir -p "$APP/Contents/MacOS"
# Removed first, then copied: a new file, not the running app's (or helper's) overwritten in place (--build-only while
# Vitro runs from this bundle).
rm -f "$APP/Contents/MacOS/Vitro"
cp "$BIN" "$APP/Contents/MacOS/Vitro"
cp Resources/Info.plist "$APP/Contents/Info.plist"
# The app icon: Resources/AppIcon.icon is an Icon Composer document; actool turns it into Assets.car and AppIcon.icns.
# Absolute paths: actool's helper resolves relative ones against its own working directory, not this one.
mkdir -p "$APP/Contents/Resources"
xcrun actool "$PWD/Resources/AppIcon.icon" --compile "$PWD/$APP/Contents/Resources" --platform macosx \
    --minimum-deployment-target 26.0 --app-icon AppIcon --output-partial-info-plist "${TMPDIR:-/tmp}/vitro-icon.plist" \
    >/dev/null || echo "run.sh: actool could not compile Resources/AppIcon.icon" >&2
# The command line (vitro help): a script beside the resources (Contents/MacOS/vitro would be Vitro on this
# case-insensitive disk), and .build/vitro linked to it.
for lproj in Resources/*.lproj; do
  [ -d "$lproj" ] || continue
  rm -rf "$APP/Contents/Resources/$(basename "$lproj")"
  cp -R "$lproj" "$APP/Contents/Resources/"
done
cp Resources/vitro "$APP/Contents/Resources/vitro"
chmod +x "$APP/Contents/Resources/vitro"
ln -sf "$PWD/$APP/Contents/Resources/vitro" .build/vitro
# The app-icons agent skill (vitro skill install), replaced as a whole so removed files do not linger.
rm -rf "$APP/Contents/Resources/Skills"
mkdir -p "$APP/Contents/Resources/Skills"
cp -R Skills/app-icons "$APP/Contents/Resources/Skills/app-icons"
find "$APP/Contents/Resources/Skills" -name .DS_Store -delete
# The iOS simulator glass helper (SimGlass/, the iOS presets): needs Xcode's iOS Simulator SDK; without it, no iOS presets.
if SimGlass/build.sh "$PWD/.build/simglass"; then
  mkdir -p "$APP/Contents/Helpers"
  for f in vitro-simglass-host vitro-simglass vitro-simglass-shim.dylib; do
    rm -f "$APP/Contents/Helpers/$f"
    cp ".build/simglass/$f" "$APP/Contents/Helpers/$f"
    codesign --force --sign - "$APP/Contents/Helpers/$f" >/dev/null 2>&1
  done
else
  echo "run.sh: the iOS simulator glass helper did not build (Xcode's iOS SDK?): no iOS presets" >&2
fi
codesign --force --sign - "$APP" >/dev/null 2>&1
[ "$1" = "--build-only" ] && { echo "$PWD/$APP"; exit 0; }
pkill -x Vitro 2>/dev/null || true
# The log goes to $TMPDIR: LaunchServices refused (-10810) to redirect output onto this external volume.
LOG="${TMPDIR:-/tmp}/vitro.log"
rm -f "$LOG"
open -n "$APP" --stdout "$LOG" --stderr "$LOG" --args "$@"
# macOS 27 does not always activate an app opened from a background shell, and SwiftUI only creates the
# window once the app is active. A second open activates the running instance.
sleep 0.5
open "$APP"
