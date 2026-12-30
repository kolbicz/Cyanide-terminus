#!/bin/bash
# SPDX-License-Identifier: GPL-3.0-only
# Owned Foundation chain and remote-call fault injection; no iPhone access.
set -euo pipefail
cd "$(dirname "${BASH_SOURCE[0]}")/../.."
sdk="$(xcrun --sdk macosx --show-sdk-path)"
out="$(mktemp "${TMPDIR:-/tmp}/cyanide-camera-control.XXXXXX")"
log="$(mktemp "${TMPDIR:-/tmp}/cyanide-camera-control-log.XXXXXX")"
trap 'rm -f "$out"' EXIT
xcrun clang -fobjc-arc -target arm64-apple-macosx14.0 -isysroot "$sdk" \
  -DCAMERA_CONTROL_FLASHLIGHT_HOST_TEST=1 -Wno-unused-function \
  -Wall -Wextra -Werror \
  tests/camera-control-flashlight/CameraControlFlashlightHostProbe.m \
  Cyanide/tweaks/camera_control_flashlight.m -framework Foundation -o "$out"
if "$out" >"$log" 2>&1; then
  awk '{ i = index($0, "CAMERA_TORCH_HOST"); if (i) print substr($0, i) }' "$log"
  rm -f "$log"
else
  echo "CAMERA_TORCH_HOST failed; full log: $log" >&2
  cat "$log"
  exit 1
fi
