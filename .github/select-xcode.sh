#!/bin/sh
# Selects the Xcode whose macOS SDK Package.swift names (its -platform_version linker flag), and fails if the runner
# has none: AppKit keys the Liquid Glass look off that recorded SDK version, so it must be the real one.
set -eu
cd "$(dirname "$0")/.."
SDK=$(sed -nE 's/.*"-Xlinker", "([0-9.]+)"\]\).*/\1/p' Package.swift)
[ -n "$SDK" ] || { echo "select-xcode: no SDK version in Package.swift" >&2; exit 1; }
for x in /Applications/Xcode_"$SDK".app /Applications/Xcode_"$SDK".*.app /Applications/Xcode.app; do
  [ -d "$x" ] || continue
  if [ "$(DEVELOPER_DIR="$x/Contents/Developer" xcrun --sdk macosx --show-sdk-version 2>/dev/null)" = "$SDK" ]; then
    sudo xcode-select -s "$x"
    xcodebuild -version
    exit 0
  fi
done
echo "select-xcode: no Xcode with the macOS $SDK SDK; installed:" >&2
ls -d /Applications/Xcode*.app >&2
exit 1
