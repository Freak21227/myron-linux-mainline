#!/system/bin/sh
# SPDX-License-Identifier: GPL-2.0
#
# Expose the myron Linux partitions (esp, linux) to a PC as USB disks while
# the phone is in TWRP. Runs ON THE PHONE, as root, in recovery.
#
# Idea from the Project-Silicium Mass Storage guide
# (github.com/Project-Silicium/Guides, SoCs/Snapdragon/Mass-Storage), which
# exports the whole /dev/block/sda. This version exports only the named
# partitions, keeps adb in the same composite gadget, and can undo itself.
#
# usage: twrp-mass-storage.sh start [esp|linux|both] [--ro]
#        twrp-mass-storage.sh stop
#        twrp-mass-storage.sh status
#
# Writes are allowed by default (that is the point: format/flash the root
# file system from the PC). Pass --ro to only read. Eject the disks on the PC
# before "stop" or a reboot, or the file systems will be left dirty.
set -eu

STATE=/tmp/myron-mass-storage.state
LOG=/tmp/myron-mass-storage.log

stop() { echo "STOP: $*" >&2; exit 1; }

[ "$(id -u)" = 0 ] || stop 'root required'
[ -n "$(getprop ro.twrp.version)" ] || [ "$(getprop init.svc.recovery)" = running ] ||
	stop 'run this from TWRP (custom recovery), not from Android'

# configfs: TWRP mounts it at /config, generic kernels at /sys/kernel/config
G=
for c in /config/usb_gadget /sys/kernel/config/usb_gadget; do
	[ -d "$c/g1" ] && { G=$c/g1; break; }
done
[ -n "$G" ] || stop 'USB gadget g1 not found in configfs'
CFG=$(ls -d "$G"/configs/*.* 2>/dev/null | head -n1)
[ -n "$CFG" ] || stop "no gadget configuration under $G/configs"
UDC=$(ls /sys/class/udc 2>/dev/null | head -n1)
[ -n "$UDC" ] || stop 'no USB device controller in /sys/class/udc'
F=$G/functions/mass_storage.0

# Partition -> block device, found by GPT name only (never by number).
part_dev() {
	dev=$(readlink -f "/dev/block/by-name/$1" 2>/dev/null) || true
	[ -b "$dev" ] || stop "partition '$1' not found (did you create esp/linux with userdata-shrink?)"
	if grep -q "^$dev " /proc/mounts; then
		stop "$1 ($dev) is mounted in TWRP: unmount it first (Mount menu, or: umount $dev)"
	fi
	echo "$dev"
}

# All gadget changes happen while the controller is unbound. That also drops
# the adb connection, so the change runs detached and adb comes back with
# the new composite (adb + mass storage) after a second.
reconfigure() {
	sleep 1
	echo "" > "$G/UDC" || true
	"$@"
	echo "$UDC" > "$G/UDC"
}

setup_luns() {
	ro=$1; shift
	# a LUN can only be added while the function is not part of a config
	[ -L "$CFG/mass_storage.0" ] && rm "$CFG/mass_storage.0"
	mkdir -p "$F"
	n=0
	for dev in "$@"; do
		mkdir -p "$F/lun.$n"
		echo 0 > "$F/lun.$n/cdrom"
		echo 0 > "$F/lun.$n/removable"
		echo "$ro" > "$F/lun.$n/ro"
		echo "$dev" > "$F/lun.$n/file"
		n=$((n + 1))
	done
	# IAD class codes: Windows needs them for a composite device
	echo 0xEF > "$G/bDeviceClass"
	echo 0x02 > "$G/bDeviceSubClass"
	echo 0x01 > "$G/bDeviceProtocol"
	ln -s "$F" "$CFG/"
}

teardown_luns() {
	if [ -d "$F" ]; then
		for l in "$F"/lun.*; do
			[ -d "$l" ] && echo "" > "$l/file" 2>/dev/null || true
		done
	fi
	[ -L "$CFG/mass_storage.0" ] && rm "$CFG/mass_storage.0"
	if [ -f "$STATE" ]; then
		. "$STATE"
		echo "$OLD_CLASS" > "$G/bDeviceClass"
		echo "$OLD_SUBCLASS" > "$G/bDeviceSubClass"
		echo "$OLD_PROTOCOL" > "$G/bDeviceProtocol"
		rm -f "$STATE"
	fi
}

cmd=${1:-status}
case $cmd in
start)
	which=both
	ro=0
	shift
	for a in "$@"; do
		case $a in
		--ro) ro=1 ;;
		*)    which=$a ;;
		esac
	done
	case $which in
	esp)   devs=$(part_dev esp) ;;
	linux) devs=$(part_dev linux) ;;
	both)  devs="$(part_dev esp) $(part_dev linux)" ;;
	*)     stop "unknown target '$which' (esp, linux or both)" ;;
	esac
	[ ! -f "$STATE" ] || stop "already started (see '$0 status'); run '$0 stop' first"
	sync
	printf 'OLD_CLASS=%s\nOLD_SUBCLASS=%s\nOLD_PROTOCOL=%s\n' \
		"$(cat "$G/bDeviceClass")" "$(cat "$G/bDeviceSubClass")" \
		"$(cat "$G/bDeviceProtocol")" > "$STATE"
	# shellcheck disable=SC2086
	setsid sh "$0" _up $ro $devs >"$LOG" 2>&1 < /dev/null &
	mode=read-write; [ "$ro" = 1 ] && mode=read-only
	echo "Exporting ($mode): $devs"
	echo "adb reconnects in a few seconds. The PC sees one disk per partition:"
	echo "  esp   = FAT32 (label ESP), linux = ext4 root (label myron-root)"
	echo "Eject them on the PC, then run: $0 stop"
	;;
stop)
	[ -f "$STATE" ] || [ -L "$CFG/mass_storage.0" ] || { echo 'not started'; exit 0; }
	setsid sh "$0" _down >"$LOG" 2>&1 < /dev/null &
	echo 'Mass storage removed; adb reconnects in a few seconds.'
	;;
status)
	echo "gadget $G, config $CFG, UDC $UDC (bound: $(cat "$G/UDC"))"
	if [ -L "$CFG/mass_storage.0" ]; then
		for l in "$F"/lun.*; do
			[ -d "$l" ] && echo "  ${l##*/}: $(cat "$l/file") ro=$(cat "$l/ro")"
		done
	else
		echo '  mass storage not active'
	fi
	[ -f "$LOG" ] && { echo "last log:"; cat "$LOG"; }
	;;
_up)   shift; reconfigure setup_luns "$@"; echo "mass storage up: $*" ;;
_down) reconfigure teardown_luns; echo "mass storage down" ;;
*)
	stop "usage: $0 start [esp|linux|both] [--ro] | stop | status"
	;;
esac
