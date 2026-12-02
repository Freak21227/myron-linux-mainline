#!/bin/bash
# SPDX-License-Identifier: GPL-2.0
# Install the kernel built in kernel/out on the myron phone while it runs
# Debian: modules (old tree kept in /root/modules-<rel>-<stamp>), extra
# firmware files, and ESP Boot/vmlinuz.efi + DTB (old ones kept as
# *.<tag>) and Boot/version.cfg (the release GRUB shows). Then reboot by
# hand (hold volume up after the logo for Linux).
#
# usage: [OUT=kernel/out] [SSH_KEY=~/.ssh/id_ed25519] deploy-kernel.sh <tag> <phone-ip> [firmware-file...]
#   <tag>           suffix for the backups of the old files, e.g. "pre-rc5"
#   <phone-ip>      the phone running Linux with sshd and root login by key
#                   (over USB: 172.16.42.1)
#   firmware files are copied to /usr/lib/firmware/qcom/kaanapali/xiaomi/myron/
# Writes only the linux root (sda36, by label) and the ESP (by partlabel).
set -euo pipefail

TAG=${1:?usage: $0 <tag> <phone-ip> [firmware-file...]}
HOST=${2:?usage: $0 <tag> <phone-ip> [firmware-file...]}
shift 2
KSRC=${KSRC:-$(cd "$(dirname "$0")/../kernel" && pwd)}
OUT=${OUT:-$KSRC/out}
# gcc build by default; an optimized clang build (kernel/.github/myron/fastbuild.sh,
# OUT=$KSRC/out-fast) leaves its make variables in fastbuild.env
MAKEVARS=(ARCH=arm64 CROSS_COMPILE=aarch64-linux-gnu-)
[ -f "$OUT/fastbuild.env" ] && . "$OUT/fastbuild.env"
SSHO=(-o ConnectTimeout=10 -o BatchMode=yes)
[ -n "${SSH_KEY:-}" ] && SSHO+=(-i "$SSH_KEY")
SSH=(ssh "${SSHO[@]}" "root@$HOST")
REL=$(cat "$OUT/include/config/kernel.release")
STAMP=$(date +%Y%m%d-%H%M%S)
STAGE=$(mktemp -d)
trap 'rm -rf "$STAGE"' EXIT

echo "== staging $REL"
make -s -C "$KSRC" O="$OUT" "${MAKEVARS[@]}" \
	INSTALL_MOD_PATH="$STAGE/mod" INSTALL_MOD_STRIP=1 modules_install
mkdir -p "$STAGE/root/usr/lib/modules" "$STAGE/root/usr/lib/firmware/qcom/kaanapali/xiaomi/myron"
mv "$STAGE/mod/lib/modules/$REL" "$STAGE/root/usr/lib/modules/"
rm -f "$STAGE/root/usr/lib/modules/$REL/build" "$STAGE/root/usr/lib/modules/$REL/source"
for f in "$@"; do
	install -m644 "$f" "$STAGE/root/usr/lib/firmware/qcom/kaanapali/xiaomi/myron/"
done
cp "$OUT/arch/arm64/boot/vmlinuz.efi" "$OUT/arch/arm64/boot/dts/qcom/kaanapali-xiaomi-myron.dtb" "$STAGE/"
(cd "$STAGE" && sha256sum vmlinuz.efi kaanapali-xiaomi-myron.dtb > boot.sha256)
# depmod on the phone regenerates the modules.* indexes: check the payload only
(cd "$STAGE/root" && find usr -type f ! -name 'modules.*' -exec sha256sum {} + > "$STAGE/root.sha256")

echo "== checks on the phone"
"${SSH[@]}" "set -e; test \"\$(readlink /lib)\" = usr/lib; test \"\$(findmnt -no LABEL /)\" = myron-root"

echo "== modules and firmware (old modules -> /root/modules-$REL-$STAMP)"
"${SSH[@]}" "set -e; [ -d /usr/lib/modules/$REL ] && cp -a /usr/lib/modules/$REL /root/modules-$REL-$STAMP || true"
tar -C "$STAGE/root" --owner=0 --group=0 -cf - usr | "${SSH[@]}" "tar -C / --no-overwrite-dir -xf - && depmod -a $REL"
"${SSH[@]}" "cd / && sha256sum -c --quiet -" < "$STAGE/root.sha256"

echo "== ESP (old files -> *.$TAG)"
scp -q "${SSHO[@]}" "$STAGE/vmlinuz.efi" "$STAGE/kaanapali-xiaomi-myron.dtb" "$STAGE/boot.sha256" "root@$HOST:/tmp/"
"${SSH[@]}" "set -e; (cd /tmp && sha256sum -c --quiet boot.sha256)
	dev=\$(readlink -f /dev/disk/by-partlabel/esp); test \"\$(blkid -o value -s LABEL \$dev)\" = ESP
	mkdir -p /mnt/esp; mountpoint -q /mnt/esp || mount -t vfat \$dev /mnt/esp
	cp /mnt/esp/Boot/vmlinuz.efi /mnt/esp/Boot/vmlinuz.efi.$TAG
	cp /mnt/esp/Boot/kaanapali-xiaomi-myron.dtb /mnt/esp/Boot/kaanapali-xiaomi-myron.dtb.$TAG
	[ -e /mnt/esp/Boot/version.cfg ] && cp /mnt/esp/Boot/version.cfg /mnt/esp/Boot/version.cfg.$TAG
	cp /tmp/vmlinuz.efi /tmp/kaanapali-xiaomi-myron.dtb /mnt/esp/Boot/
	echo 'set myron_version=\"$REL\"' > /mnt/esp/Boot/version.cfg
	cd /mnt/esp/Boot && cp /tmp/boot.sha256 . && sha256sum -c --quiet boot.sha256 && rm boot.sha256
	cd /; sync; umount /mnt/esp; rm -f /tmp/vmlinuz.efi /tmp/kaanapali-xiaomi-myron.dtb /tmp/boot.sha256"
cat "$STAGE/boot.sha256"
echo "== done: reboot, hold volume up after the logo. Rollback: ESP Boot/*.$TAG"
