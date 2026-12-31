#!/usr/bin/env bash
# Atria on the Mac: real UIKit (Mac Catalyst), stand-ins for SpringBoard's
# classes, RemoteCall replaced by direct calls. No window, no simulator.
set -euo pipefail
cd "$(dirname "$0")"
TMP="$(mktemp -d)"
trap 'rm -rf "$TMP"' EXIT
SDK="$(xcrun --sdk macosx --show-sdk-path)"
T="$(cd ../../Cyanide/tweaks && pwd)"
# Once a minute is too slow to wait for.
sed -e 's/^#define AT_EVERY .*/#define AT_EVERY 0.1/' -e 's/^#define AT_HOLD .*/#define AT_HOLD 0.3/' \
    -e "s|^#define AT_WEATHER .*|#define AT_WEATHER @\"file://$TMP/weather.json?%.2f,%.2f,%@\"|" -e "s|#import \"\\.\\./|#import \"$T/../|" "$T/atria.m" > "$TMP/atria.m"
[ "$(grep -cE 'AT_EVERY 0.1|AT_HOLD 0.3|AT_WEATHER @"file' "$TMP/atria.m")" = 3 ]
# The app's own words for the weather, without the rest of that file.
{ echo '#import <Foundation/Foundation.h>'; sed -n '/^NSString \*CyanideNiceBarWeatherSummary(/,/^}/p' "$T/../NiceBarSettingsSupport.m"; } > "$TMP/summary.m"
xcrun --sdk macosx clang -target "$(uname -m)-apple-ios18.0-macabi" -g -fobjc-arc -Wall -I"$T" \
    -iframework "$SDK/System/iOSSupport/System/Library/Frameworks" \
    -Wno-objc-method-access -Wno-nullability-completeness -Wno-deprecated-declarations -Wno-undeclared-selector \
    -framework UIKit -framework QuartzCore -framework Foundation -framework CoreGraphics \
    test_atria.m "$TMP/atria.m" "$TMP/summary.m" -o "$TMP/t"
NSZombieEnabled=YES "$TMP/t" "$TMP/weather.json"
