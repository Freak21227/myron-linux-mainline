#!/bin/bash
# SPDX-License-Identifier: GPL-2.0
# Build a TWRP-installable kernel zip from a kernel build directory.
#   mkpkg.sh <out-dir> <name> <tag> [src-desc]
# CMDLINE_ADD="a=b c=d": kernel parameters install.sh adds to myron_base in grub.cfg
# e.g. mkpkg.sh kernel/out-fast dp4 pre-dp4 "myron/all 944d2bd"
# <tag> names the backups of the old ESP files (Boot/*.<tag>) that rollback.sh restores.
# Output: $DEST (default tools/twrp-kernel-package/out)/myron-<name>-kernel.zip
set -euo pipefail
OUT=$1 NAME=$2 TAG=$3 SRC=${4:-}
HERE=$(cd "$(dirname "$0")" && pwd)
KSRC=${KSRC:-$(cd "$HERE/../../kernel" && pwd)}
DEST=${DEST:-$HERE/out}
P=$DEST/$NAME
rm -rf "$P"; mkdir -p "$P/boot" "$P/stage"

# the release the kernel really has (kernel.release can differ: setlocalversion "+")
REL=$(sed -n 's/^#define UTS_RELEASE "\(.*\)"/\1/p' "$OUT/include/generated/utsrelease.h")
[ -n "$REL" ] || { echo "no UTS_RELEASE" >&2; exit 1; }
strings "$OUT/vmlinux" | grep -cF "Linux version $REL (" >/dev/null || { echo "vmlinux is not $REL" >&2; exit 1; }

MAKEVARS=(ARCH=arm64 CROSS_COMPILE=aarch64-linux-gnu-)
[ -f "$OUT/fastbuild.env" ] && . "$OUT/fastbuild.env"
make -s -C "$KSRC" O="$OUT" "${MAKEVARS[@]}" INSTALL_MOD_PATH="$P/stage/mod" INSTALL_MOD_STRIP=1 modules_install
echo "$REL" > "$OUT/include/config/kernel.release"
got=$(ls "$P/stage/mod/lib/modules")
mkdir -p "$P/stage/root/usr/lib/modules"
mv "$P/stage/mod/lib/modules/$got" "$P/stage/root/usr/lib/modules/$REL"
rm -f "$P/stage/root/usr/lib/modules/$REL/build" "$P/stage/root/usr/lib/modules/$REL/source"
depmod -b "$P/stage/root/usr" -F "$OUT/System.map" -e "$REL" 2>&1 | head -5
vm=$(strings "$(find "$P/stage/root" -name '*.ko' -print -quit)" | sed -n 's/^vermagic=\([^ ]*\).*/\1/p')
[ "$vm" = "$REL" ] || { echo "vermagic $vm != $REL" >&2; exit 1; }

cp "$OUT/arch/arm64/boot/vmlinuz.efi" "$OUT/arch/arm64/boot/dts/qcom/kaanapali-xiaomi-myron.dtb" "$P/boot/"
(cd "$P/stage/root" && tar --owner=0 --group=0 --numeric-owner --format=gnu -cf "$P/modules.tar" "usr/lib/modules/$REL" &&
	find usr -type f | sort | xargs sha256sum > "$P/MODULES.sha256")
# optional files for the root file system: EXTRA_ROOT=<dir with usr/...>
if [ -n "${EXTRA_ROOT:-}" ]; then
	(cd "$EXTRA_ROOT" && find . -mindepth 1 -maxdepth 1 | grep -qvx './usr') && { echo "EXTRA_ROOT may only hold usr/" >&2; exit 1; }
	(cd "$EXTRA_ROOT" && tar --owner=0 --group=0 --numeric-owner --format=gnu --no-recursion -cf "$P/extra.tar" $(find usr -mindepth 2 | sort) &&
		find usr -type f | sort | xargs sha256sum > "$P/EXTRA.sha256")
fi
for t in install rollback; do
	sed -e "s|@REL@|$REL|g" -e "s|@TAG@|$TAG|g" -e "s|@NAME@|$NAME|g" -e "s|@SRC@|$SRC|g" -e "s|@CMDLINE@|${CMDLINE_ADD:-}|g" \
		"$HERE/$t.sh.tmpl" > "$P/$t.sh"
	sh -n "$P/$t.sh"
done
cat > "$P/README.txt" <<EOF
myron kernel package "$NAME" - $REL
Source: $SRC

Install in TWRP:
  1) from the PC:   adb push myron-$NAME-kernel.zip /tmp/
  2) TWRP terminal:
       cd /tmp && rm -rf k && mkdir k && cd k && unzip -o ../myron-$NAME-kernel.zip
       sh install.sh
  3) reboot, hold Volume Up after the logo -> GRUB -> "myron-linux $REL"

Undo: in TWRP, sh rollback.sh
EOF
rm -rf "$P/stage"
(cd "$P" && sha256sum boot/vmlinuz.efi boot/kaanapali-xiaomi-myron.dtb modules.tar MODULES.sha256 install.sh rollback.sh README.txt \
	$( [ -f "$P/extra.tar" ] && echo extra.tar EXTRA.sha256) > SHA256SUMS)
python3 -I - "$P" "$DEST/myron-$NAME-kernel.zip" <<'EOF'
import os, sys, zipfile
src, dst = sys.argv[1], sys.argv[2]
with zipfile.ZipFile(dst, 'w', zipfile.ZIP_DEFLATED, compresslevel=9) as z:
    for f in ['README.txt', 'install.sh', 'rollback.sh', 'SHA256SUMS', 'MODULES.sha256',
              'modules.tar', 'boot/vmlinuz.efi', 'boot/kaanapali-xiaomi-myron.dtb',
              'extra.tar', 'EXTRA.sha256']:
        if os.path.exists(os.path.join(src, f)):
            z.write(os.path.join(src, f), f)
EOF
ls -l "$DEST/myron-$NAME-kernel.zip"; sha256sum "$DEST/myron-$NAME-kernel.zip"
