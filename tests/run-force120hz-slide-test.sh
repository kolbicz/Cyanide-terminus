#!/bin/sh
# SPDX-License-Identifier: GPL-3.0-only
set -eu
cd "$(dirname "$0")/.."
binary="$(mktemp "${TMPDIR:-/tmp}/force120-slide.XXXXXX")"
trap 'rm -f "$binary"' EXIT
xcrun clang -std=c11 -Wall -Wextra -Werror tests/force120hz_slide_test.c -o "$binary"
"$binary"
