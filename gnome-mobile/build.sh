#!/bin/bash
# SPDX-License-Identifier: GPL-2.0
# Build GNOME Shell Mobile 51.1.mobile.23 with the myron fixes into /usr/local,
# on the phone (Debian testing, arm64). Takes a few hours on the phone.
#
#   sudo apt build-dep mutter gnome-shell gnome-settings-daemon   # deb-src needed
#   sudo ./build.sh [SRC]         # SRC default /root/src/gnome-mobile
#
# Then optionally: sudo SRC=$(dirname SRC) ./mkdebs.sh  -> .debs of exactly that install.
set -euo pipefail
HERE=$(cd "$(dirname "$0")" && pwd)
SRC=${1:-/root/src/gnome-mobile}
PFX=/usr/local
export PKG_CONFIG_PATH=$PFX/lib/aarch64-linux-gnu/pkgconfig:$PFX/lib/pkgconfig:$PFX/share/pkgconfig
log() { echo "=== $(date +%T) $*"; }

fetch() { # name url commit [patch]
	local name=$1 url=$2 rev=$3 patch=${4:-}
	if [ ! -d "$SRC/$name/.git" ]; then
		git clone --recurse-submodules "$url" "$SRC/$name"
	fi
	git -C "$SRC/$name" fetch --tags origin
	git -C "$SRC/$name" checkout -f "$rev"
	git -C "$SRC/$name" submodule update --init --recursive
	if [ -n "$patch" ]; then
		git -C "$SRC/$name" apply --check "$patch" && git -C "$SRC/$name" apply "$patch"
	fi
}

build() { # name meson-args...
	local name=$1; shift
	log "configure $name"
	rm -rf "$SRC/$name/_build"
	meson setup "$SRC/$name/_build" "$SRC/$name" --prefix=$PFX --buildtype=release "$@"
	log "compile + install $name"
	ninja -C "$SRC/$name/_build"
	ninja -C "$SRC/$name/_build" install
	ldconfig
}

mkdir -p "$SRC"
M=https://gitlab.gnome.org/World/MobileShell
fetch mutter-mobile "$M/mutter-mobile.git" f72ccc6e1bf7c16b58df092051efa8003be3c86e "$HERE/patches/mutter-mobile-myron.diff"
fetch gnome-shell-mobile "$M/gnome-shell-mobile.git" 35389b1b254bad81406e7736b33cb3fc7cb8548b "$HERE/patches/gnome-shell-mobile-myron.diff"
fetch gnome-settings-daemon-mobile "$M/gnome-settings-daemon-mobile.git" 702b09bb39998411e35d3e2a2bc57e1ac642976d

build mutter-mobile -Dtests=disabled -Dremote_desktop=true -Dprofiler=false -Dinstalled_tests=false
build gnome-shell-mobile -Dtests=false --libdir=lib -Dportal_helper=false -Dextensions-tool:bash_completion=enabled -Dman=false
build gnome-settings-daemon-mobile
glib-compile-schemas $PFX/share/glib-2.0/schemas
log "done: restart gdm (or reboot)"
