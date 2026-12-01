#!/bin/sh
# SPDX-License-Identifier: GPL-2.0
# Collect Plymouth (boot splash) into an overlay tree for mkinitramfs.py.
# Run on the phone's Linux (Debian paths; plymouth + a theme installed):
#   ./plymouth-overlay.sh /tmp/plymouth-overlay [theme]
# then on the PC (or the phone):
#   python3 -I mkinitramfs.py --busybox ... --firmware ... --overlay /tmp/plymouth-overlay -o initramfs.img
# The init starts plymouthd when "splash" is on the command line and hands it
# over to the root file system; add a drop-in there so a second plymouthd is
# not started (see docs/GUIDE.md).
set -eu
OUT=${1:?usage: $0 <out-dir> [theme]}
THEME=${2:-$(plymouth-set-default-theme 2>/dev/null || echo spinner)}
P=$(dirname "$(find /usr/lib -path '*/plymouth/two-step.so' | head -n1)")
[ -d "$P" ] || { echo "plymouth plugins not found" >&2; exit 1; }
[ ! -e "$OUT" ] || { echo "$OUT exists" >&2; exit 1; }
FILES="/usr/sbin/plymouthd /usr/bin/plymouth $P/two-step.so $P/details.so $P/text.so $P/script.so $P/renderers/drm.so $P/renderers/frame-buffer.so"
LIBS=$(for f in $FILES; do [ -e "$f" ] && ldd "$f"; done | awk '/=>/{print $3} /ld-linux/{print $1}' | sort -u)
for f in $FILES $LIBS; do
	[ -e "$f" ] || continue
	mkdir -p "$OUT$(dirname "$f")"
	cp -L "$f" "$OUT$f"
done
mkdir -p "$OUT/usr/share/plymouth/themes" "$OUT/etc/plymouth"
cp /usr/share/plymouth/plymouthd.defaults "$OUT/usr/share/plymouth/"
for t in "$THEME" spinner details text; do
	[ -d "/usr/share/plymouth/themes/$t" ] && cp -a "/usr/share/plymouth/themes/$t" "$OUT/usr/share/plymouth/themes/"
done
printf '[Daemon]\nTheme=%s\nShowDelay=0\nDeviceTimeout=8\n' "$THEME" > "$OUT/etc/plymouth/plymouthd.conf"
du -sh "$OUT"
