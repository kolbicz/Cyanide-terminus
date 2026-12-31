#!/usr/bin/env bash
# jinsb scripts on the Mac: real UIKit and JavaScriptCore (Mac Catalyst),
# stand-ins for SpringBoard's status bar, RemoteCall replaced by direct calls.
# No window, no simulator. Pass the DuoBar package file to run that as well,
# and a path for a picture of it.
set -euo pipefail
PACKAGE="${1:+$(cd "$(dirname "$1")" && pwd)/$(basename "$1")}"
cd "$(dirname "$0")"
TMP="$(mktemp -d)"
# The programs have names of their own, so that two runs at a time don't share saved settings.
trap 'rm -rf "$TMP"; for t in test tagged; do defaults delete cyanide-jinsb-$t-$$ >/dev/null 2>&1 || true; rm -f ~/Library/Preferences/cyanide-jinsb-$t-$$.plist; done' EXIT
SDK="$(xcrun --sdk macosx --show-sdk-path)"
T="$(cd ../../Cyanide/tweaks && pwd)"
sed -e 's/usleep(2000000)/usleep(1000)/' -e "s|#import \"\\.\\./|#import \"$T/../|" "$T/jinsb.m" > "$TMP/jinsb.m"
grep -q 'usleep(1000)' "$TMP/jinsb.m"
{ echo '#import <Foundation/Foundation.h>'
  sed -n -e '/^void repotweaks_param_add_details(/,/^}/p' -e '/^NSString \*repotweaks_param_slider_text(/,/^}/p' "$T/RepoTweaks.m"; } > "$TMP/params.m"
build() {   # architecture, name
    xcrun --sdk macosx clang -target "$1-apple-ios18.0-macabi" -g -fobjc-arc -Wall -I"$T" \
        -iframework "$SDK/System/iOSSupport/System/Library/Frameworks" \
        -Wno-objc-method-access -Wno-nullability-completeness -Wno-deprecated-declarations -Wno-undeclared-selector \
        -framework UIKit -framework QuartzCore -framework Foundation -framework CoreGraphics \
        test_jinsb.m "$TMP/jinsb.m" "$TMP/params.m" -o "$TMP/$2"
}
# Like SpringBoard, without JavaScriptCore's compiler.
export JSC_useJIT=0
# As on an iPhone with memory tagging (iPhone 17 and later): signed pointers, tagged heap addresses. Needs an M5 or later.
TAGGED=
if [ "$(sysctl -n hw.optional.arm.FEAT_MTE 2>/dev/null)" = 1 ]; then
    build arm64e cyanide-jinsb-tagged-$$
    codesign -s - -f --entitlements tagged.entitlements "$TMP/cyanide-jinsb-tagged-$$" 2>/dev/null
    "$TMP/cyanide-jinsb-tagged-$$" ${PACKAGE:+"$PACKAGE"} > "$TMP/tagged.txt" 2>&1 & TAGGED=$!
fi
build "$(uname -m)" cyanide-jinsb-test-$$
FAILED=0
NSZombieEnabled=YES "$TMP/cyanide-jinsb-test-$$" ${PACKAGE:+"$PACKAGE"} ${2:+"$2"} || FAILED=1
if [ -n "$TAGGED" ]; then
    echo "--- with memory tagging"
    wait $TAGGED || { echo "FAIL: exit $? with memory tagging"; FAILED=1; }
    cat "$TMP/tagged.txt"
else
    echo "--- not run with memory tagging: this Mac doesn't have it"
fi
exit $FAILED
