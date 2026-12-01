#!/bin/bash
# SPDX-License-Identifier: MIT
#
# Build Turnip (Mesa's Vulkan driver for Adreno) for the Adreno 840 of the
# POCO F8 Ultra: Mesa main at the commit in BASE + the patches in patches/
# (DroidDeck A8XX fixes/features, adapted to that commit).
#
# Run it on an aarch64 Linux (the phone itself works: ~10 min on Oryon).
# Only the Vulkan driver is built; the system Mesa (GL, EGL) is not touched.
#
# usage: ./build-turnip.sh [--prefix DIR] [--src DIR] [--deps] [--jobs N]
#   --prefix  install dir (default ~/.local/turnip-myron)
#   --src     Mesa checkout (default ~/src/mesa-turnip; cloned if missing)
#   --deps    install build dependencies first (apt, dnf or pacman; sudo)
#
# Use it per program:
#   VK_ICD_FILENAMES=<prefix>/share/vulkan/icd.d/freedreno_icd.aarch64.json vkcube
set -euo pipefail

HERE=$(cd "$(dirname "$0")" && pwd)
PREFIX=$HOME/.local/turnip-myron
SRC=$HOME/src/mesa-turnip
JOBS=$(nproc)
DEPS=0
MESA_URL=https://gitlab.freedesktop.org/mesa/mesa.git
BRANCH=myron/turnip

while [ $# -gt 0 ]; do
	case $1 in
	--prefix) PREFIX=$2; shift 2 ;;
	--src)    SRC=$2; shift 2 ;;
	--jobs)   JOBS=$2; shift 2 ;;
	--deps)   DEPS=1; shift ;;
	*) echo "usage: $0 [--prefix DIR] [--src DIR] [--deps] [--jobs N]" >&2; exit 1 ;;
	esac
done

die() { echo "error: $*" >&2; exit 1; }
[ "$(uname -m)" = aarch64 ] || die "build on aarch64 (the phone, or an arm64 machine/container)"
BASE=$(tr -d ' \n' < "$HERE/BASE")

if [ $DEPS = 1 ]; then
	if command -v apt-get >/dev/null; then
		sudo apt-get install -y git meson ninja-build pkg-config python3-mako python3-yaml \
			python3-packaging bison flex glslang-tools libdrm-dev libexpat1-dev \
			libwayland-dev wayland-protocols libwayland-egl-backend-dev libx11-dev \
			libxext-dev libxrandr-dev libxshmfence-dev libx11-xcb-dev libxcb-dri3-dev \
			libxcb-present-dev libxcb-randr0-dev libxcb-shm0-dev libxcb-sync-dev \
			libxcb-xfixes0-dev libzstd-dev zlib1g-dev libudev-dev
	elif command -v dnf >/dev/null; then
		sudo dnf install -y git meson ninja-build pkgconf python3-mako python3-pyyaml \
			python3-packaging bison flex glslang libdrm-devel expat-devel wayland-devel \
			wayland-protocols-devel libX11-devel libXext-devel libXrandr-devel \
			libxshmfence-devel libxcb-devel libzstd-devel zlib-devel systemd-devel
	elif command -v pacman >/dev/null; then
		sudo pacman -S --needed --noconfirm git meson ninja pkgconf python-mako python-yaml \
			python-packaging bison flex glslang libdrm expat wayland wayland-protocols \
			libx11 libxext libxrandr libxshmfence libxcb zstd zlib systemd-libs
	else
		die "unknown package manager: install the Mesa build dependencies by hand"
	fi
fi

if [ ! -d "$SRC/.git" ]; then
	echo "== cloning Mesa into $SRC"
	mkdir -p "$(dirname "$SRC")"
	git clone --filter=blob:none "$MESA_URL" "$SRC"
fi
cd "$SRC"
git cat-file -e "$BASE^{commit}" 2>/dev/null || git fetch origin main
git cat-file -e "$BASE^{commit}" || die "Mesa commit $BASE not found"
[ -z "$(git status --porcelain --untracked-files=no)" ] || die "$SRC has local changes"

echo "== $BRANCH = Mesa $BASE + $(ls "$HERE"/patches/*.patch | wc -l) patches"
git checkout -q -B "$BRANCH" "$BASE"
git -c user.name="${GIT_AUTHOR_NAME:-myron}" -c user.email="${GIT_AUTHOR_EMAIL:-myron@localhost}" \
	am -q --3way "$HERE"/patches/*.patch || die "a patch did not apply (git am --abort to undo)"

echo "== configure"
meson setup build-turnip --wipe 2>/dev/null || meson setup build-turnip
meson configure build-turnip \
	-Dprefix="$PREFIX" -Dbuildtype=release -Db_ndebug=true \
	-Dvulkan-drivers=freedreno -Dgallium-drivers= -Dfreedreno-kmds=msm \
	-Dplatforms=x11,wayland -Dopengl=false -Degl=disabled -Dglx=disabled \
	-Dgles1=disabled -Dgles2=disabled -Dgbm=disabled -Dllvm=disabled \
	-Dvalgrind=disabled -Dlibunwind=disabled -Dbuild-tests=false

echo "== build ($JOBS jobs)"
ninja -C build-turnip -j "$JOBS"
ninja -C build-turnip install >/dev/null

ICD=$PREFIX/share/vulkan/icd.d/freedreno_icd.aarch64.json
[ -f "$ICD" ] || die "ICD file not installed: $ICD"
echo
echo "Turnip installed in $PREFIX"
echo "Test:  VK_ICD_FILENAMES=$ICD vulkaninfo --summary"
echo "Make it the default for your user:  echo 'export VK_ICD_FILENAMES=$ICD' >> ~/.profile"
