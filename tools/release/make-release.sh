#!/bin/bash
# SPDX-License-Identifier: GPL-2.0
# Assemble the files of a GitHub release from a kernel build directory.
#
#   make-release.sh <kernel-out-dir> <busybox-static-aarch64> [dest]
#
# dest (default tools/release/out/<release>) gets:
#   vmlinuz.efi, kaanapali-xiaomi-myron.dtb, config      the kernel
#   modules-<release>.tar.gz                             usr/lib/modules/<release>
#   initramfs-nofw.img                                   busybox /init, NO firmware
#   myron-esp-<release>.zip                              ESP contents (GRUB, kernel, DTB,
#                                                        initramfs-nofw, version.cfg)
#   myron-<release>-twrp.zip                             TWRP installer (tools/twrp-kernel-package)
#   myron-linux-mainline-<commit>.tar.gz                 snapshot of this repository (no kernel/)
#   myron-*.deb                                          GNOME Shell Mobile + Mesa debs, when
#                                                        GNOME_DEBS=<dir with them> is set
#   NOTES.md, SHA256SUMS
#
# No firmware blob goes into any file: the script stops if it finds one.
# Publishing is separate (tools/release/publish-release.sh, draft by default).
set -euo pipefail

OUT=$(readlink -f "${1:?usage: $0 <kernel-out-dir> <busybox> [dest]}")
BUSYBOX=$(readlink -f "${2:?usage: $0 <kernel-out-dir> <busybox> [dest]}")
HERE=$(cd "$(dirname "$0")" && pwd)
TOP=$(cd "$HERE/../.." && pwd)
KSRC=${KSRC:-$TOP/kernel}

REL=$(sed -n 's/^#define UTS_RELEASE "\(.*\)"/\1/p' "$OUT/include/generated/utsrelease.h")
[ -n "$REL" ] || { echo "no UTS_RELEASE in $OUT" >&2; exit 1; }
strings "$OUT/vmlinux" | grep -cF "Linux version $REL (" >/dev/null || { echo "$OUT/vmlinux is not $REL" >&2; exit 1; }
KCOMMIT=$(git -C "$KSRC" rev-parse --short=12 HEAD)
UCOMMIT=$(git -C "$TOP" rev-parse --short=7 HEAD)
DEST=${3:-$HERE/out/$REL}
rm -rf "$DEST"; mkdir -p "$DEST"
T=$(mktemp -d); trap 'rm -rf "$T"' EXIT

echo "== kernel $REL ($KCOMMIT)"
cp "$OUT/arch/arm64/boot/vmlinuz.efi" "$OUT/arch/arm64/boot/dts/qcom/kaanapali-xiaomi-myron.dtb" "$DEST/"
cp "$OUT/.config" "$DEST/config"
if grep -q '^CONFIG_EXTRA_FIRMWARE="[^"]' "$OUT/.config"; then
	echo "CONFIG_EXTRA_FIRMWARE is set: the kernel would carry firmware" >&2; exit 1
fi

echo "== modules"
MAKEVARS=(ARCH=arm64 CROSS_COMPILE=aarch64-linux-gnu-)
# shellcheck disable=SC1091
[ -f "$OUT/fastbuild.env" ] && . "$OUT/fastbuild.env"
make -s -C "$KSRC" O="$OUT" "${MAKEVARS[@]}" INSTALL_MOD_PATH="$T/mod" INSTALL_MOD_STRIP=1 modules_install
echo "$REL" > "$OUT/include/config/kernel.release"
got=$(ls "$T/mod/lib/modules")
mkdir -p "$T/root/usr/lib/modules"
mv "$T/mod/lib/modules/$got" "$T/root/usr/lib/modules/$REL"
rm -f "$T/root/usr/lib/modules/$REL/build" "$T/root/usr/lib/modules/$REL/source"
depmod -b "$T/root/usr" -F "$OUT/System.map" -e "$REL" 2>&1 | head -5
tar -C "$T/root" --owner=0 --group=0 --numeric-owner -czf "$DEST/modules-$REL.tar.gz" "usr/lib/modules/$REL"

echo "== initramfs (no firmware)"
python3 -I "$TOP/dualboot/esp/mkinitramfs.py" --busybox "$BUSYBOX" -o "$DEST/initramfs-nofw.img"

echo "== ESP zip"
E=$T/esp
mkdir -p "$E/EFI/BOOT" "$E/Boot"
cp -r "$TOP/dualboot/esp/grub/BOOTAA64.EFI" "$TOP/dualboot/esp/grub/arm64-efi" "$TOP/dualboot/esp/grub/fonts" "$E/EFI/BOOT/"
cp "$TOP/dualboot/esp/grub.cfg" "$E/EFI/BOOT/"
cp "$DEST/vmlinuz.efi" "$DEST/kaanapali-xiaomi-myron.dtb" "$E/Boot/"
cp "$DEST/initramfs-nofw.img" "$E/Boot/initramfs.img"
echo "set myron_version=\"$REL\"" > "$E/Boot/version.cfg"
(cd "$E" && find . -type f | sort | sed 's|^\./||' | xargs sha256sum) > "$T/esp.sha256"
mv "$T/esp.sha256" "$E/SHA256SUMS"
(cd "$E" && python3 -I - "$DEST/myron-esp-$REL.zip" <<'EOF'
import os, sys, zipfile
with zipfile.ZipFile(sys.argv[1], 'w', zipfile.ZIP_DEFLATED, compresslevel=9) as z:
    for root, _, files in sorted(os.walk('.')):
        for f in sorted(files):
            p = os.path.join(root, f)[2:]
            z.write(p, p)
EOF
)

echo "== TWRP zip"
CMDLINE_ADD=${CMDLINE_ADD-mem_sleep_default=s2idle} DEST="$T/twrp" KSRC="$KSRC" \
	"$TOP/tools/twrp-kernel-package/mkpkg.sh" "$OUT" "$REL" pre-update "myron/all $KCOMMIT" >/dev/null
mv "$T/twrp/myron-$REL-kernel.zip" "$DEST/myron-$REL-twrp.zip"

echo "== repository snapshot"
git -C "$TOP" archive --format=tar.gz --prefix="myron-linux-mainline-$UCOMMIT/" \
	-o "$DEST/myron-linux-mainline-$UCOMMIT.tar.gz" HEAD

if [ -n "${GNOME_DEBS:-}" ]; then
	echo "== GNOME debs from $GNOME_DEBS"
	cp "$GNOME_DEBS"/myron-*.deb "$DEST/"
fi

echo "== firmware check"
bad=$(for z in "$DEST"/*.zip; do python3 -I -c 'import sys,zipfile; print("\n".join(zipfile.ZipFile(sys.argv[1]).namelist()))' "$z"; done
	for t in "$DEST"/*.tar.gz; do tar -tzf "$t"; done
	for d in "$DEST"/*.deb; do [ -e "$d" ] && dpkg-deb -c "$d" | awk '{print $NF}'; done) || true
fw=$(printf '%s\n' "$bad" | grep -iE '\.(mbn|mdt|b[0-9]{2}|jsn|tlv)$|gen80200_|/lib/firmware/.+[^/]$|tfa98xx|acdb|vpu40|amss|regdb' |
	grep -vE '^usr/lib/modules/|\.ko$' || true)
[ -z "$fw" ] || { echo "firmware found in the release:" >&2; echo "$fw" >&2; exit 1; }

sed -e "s|@REL@|$REL|g" -e "s|@KCOMMIT@|$KCOMMIT|g" -e "s|@UCOMMIT@|$UCOMMIT|g" "$HERE/NOTES.md.tmpl" > "$DEST/NOTES.md"
(cd "$DEST" && sha256sum -- * | grep -v ' SHA256SUMS$' > SHA256SUMS)
ls -l "$DEST"
