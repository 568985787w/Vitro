#!/bin/sh
# Builds the iOS simulator glass helper into $1 (default .build/simglass), only what changed:
#   vitro-simglass-host   macOS: serves the simulator's Metal and IOSurface, spawns the helper (host.m)
#   vitro-simglass        iOS simulator: draws the glass (Helper.swift, tramp.s)
#   vitro-simglass-shim.dylib   iOS simulator: inserted into the helper (shim.m)
# Needs Xcode's iOS Simulator SDK; run.sh copies the three into Vitro.app/Contents/Helpers.
set -e
cd "$(dirname "$0")"
OUT="${1:-../.build/simglass}"
mkdir -p "$OUT"
SIM="arm64-apple-ios26.0-simulator"   # one build serves iOS 26 and 27 runtimes
newer() { t="$1"; shift; [ ! -e "$t" ] || [ -n "$(find "$@" -newer "$t")" ]; }

if newer "$OUT/vitro-simglass-host" host.m; then
  xcrun clang -fobjc-arc -O2 -mmacosx-version-min=26.0 -framework Foundation -framework Metal host.m -o "$OUT/vitro-simglass-host"
fi
if newer "$OUT/vitro-simglass-shim.dylib" shim.m; then
  xcrun -sdk iphonesimulator clang -fobjc-arc -O2 -target "$SIM" -dynamiclib -framework Foundation shim.m \
    -o "$OUT/vitro-simglass-shim.dylib"
fi
if newer "$OUT/vitro-simglass" Helper.swift tramp.s; then
  xcrun -sdk iphonesimulator clang -c -target "$SIM" tramp.s -o "$OUT/tramp.o"
  xcrun -sdk iphonesimulator swiftc -target "$SIM" -swift-version 5 -O Helper.swift "$OUT/tramp.o" -o "$OUT/vitro-simglass"
fi
