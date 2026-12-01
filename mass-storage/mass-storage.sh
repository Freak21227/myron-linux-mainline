#!/bin/sh
# SPDX-License-Identifier: GPL-2.0
# Run on the PC: push twrp-mass-storage.sh to the phone (in TWRP) and run it.
#   ./mass-storage.sh start [esp|linux|both] [--ro]
#   ./mass-storage.sh stop | status
# ADB=adb.exe works from WSL/Windows; ANDROID_SERIAL selects a device.
set -eu
ADB=${ADB:-adb}
HERE=$(cd "$(dirname "$0")" && pwd)
[ "$("$ADB" get-state 2>/dev/null)" = recovery ] ||
	{ echo "phone is not in recovery (adb get-state != recovery)" >&2; exit 1; }
"$ADB" push -q "$HERE/twrp-mass-storage.sh" /tmp/twrp-mass-storage.sh
"$ADB" shell sh /tmp/twrp-mass-storage.sh "$@"
