#!/bin/bash
# SPDX-License-Identifier: GPL-2.0
# Package the GNOME Shell Mobile stack (and our Mesa) that is installed in
# /usr/local into .debs, taking the exact installed files listed in each
# meson install-log.txt (= what was tested on the phone; nothing is rebuilt).
# Run as root on the phone after build.sh; SRC = build.sh's source folder.
set -euo pipefail
SRC=${SRC:-/root/src}
OUT=${OUT:-$PWD/gnome-mobile-debs}
WORK=$(mktemp -d)
trap 'rm -rf "$WORK"' EXIT
mkdir -p "$OUT"

GV=51.1.mobile.23+myron3
MV=27.0.0~devel+git$(git -C $SRC/mesa rev-parse --short HEAD)+myron1

# Generated caches are rebuilt by postinst; udev rules are identical to the
# ones shipped by Debian's mutter-common / gnome-settings-daemon-common.
EXCL='(/icon-theme\.cache|/gschemas\.compiled|/mimeinfo\.cache|^/usr/lib/udev/)'

mkpkg() { # name version builddir srcdir extra-depends description
	local name=$1 ver=$2 bld=$3 srcdir=$4 extra=$5 desc=$6
	local root=$WORK/$name doc
	mkdir -p "$root/DEBIAN"
	grep -v '^#' "$bld/meson-logs/install-log.txt" | grep -Ev "$EXCL" |
		while read -r f; do cp -a --parents "$f" "$root"; done

	doc=$root/usr/local/share/doc/$name
	mkdir -p "$doc"
	{ echo "source: $(git -C "$srcdir" remote get-url origin 2>/dev/null || echo local)"
	  echo "commit: $(git -C "$srcdir" describe --always --tags 2>/dev/null) $(git -C "$srcdir" rev-parse HEAD)"
	  echo "built:  $(stat -c %y "$bld/meson-logs/install-log.txt")"
	  echo "meson options:"; meson introspect --buildoptions "$bld" |
		python3 -c 'import json,sys;[print("  %s=%s"%(o["name"],o["value"])) for o in json.load(sys.stdin) if o["section"]=="user"]'
	} > "$doc/BUILD-INFO"
	git -C "$srcdir" diff > "$doc/myron-local-changes.diff" || true
	[ -s "$doc/myron-local-changes.diff" ] || rm "$doc/myron-local-changes.diff"

	# shared library dependencies
	local elfs=() shl=""
	while IFS= read -r -d '' f; do
		file -b "$f" | grep -q '^ELF' && elfs+=("$f")
	done < <(find "$root/usr" -type f -print0)
	if [ ${#elfs[@]} -gt 0 ]; then
		mkdir -p "$WORK/sd/debian"; printf 'Source: x\n\nPackage: x\nArchitecture: arm64\n' > "$WORK/sd/debian/control"
		shl=$(cd "$WORK/sd" && dpkg-shlibdeps -O --ignore-missing-info \
			-l"$root/usr/local/lib/aarch64-linux-gnu" -l"$root/usr/local/lib" \
			-l"$root/usr/local/lib/gnome-shell" -l"$root/usr/local/lib/aarch64-linux-gnu/mutter-51" \
			"${elfs[@]}" 2>"$WORK/$name.shlibdeps.log" | sed -n 's/^shlibs:Depends=//p')
	fi
	local deps=$shl; [ -n "$extra" ] && deps="${deps:+$deps, }$extra"

	cat > "$root/DEBIAN/control" <<-EOF
	Package: $name
	Version: $ver
	Architecture: arm64
	Maintainer: myron local build <root@myron>
	Installed-Size: $(du -sk --exclude=DEBIAN "$root" | cut -f1)
	Depends: $deps
	Section: local
	Priority: optional
	Description: $desc
	 Built natively on the POCO F8 Ultra (myron) and installed to /usr/local,
	 where it takes precedence over the Debian packages it depends on.
	EOF
	cat > "$root/DEBIAN/postinst" <<-'EOF'
	#!/bin/sh
	set -e
	ldconfig
	[ -d /usr/local/share/glib-2.0/schemas ] && glib-compile-schemas /usr/local/share/glib-2.0/schemas || true
	[ -d /usr/local/share/icons/hicolor ] && gtk-update-icon-cache -q -f /usr/local/share/icons/hicolor 2>/dev/null || true
	[ -d /usr/local/share/applications ] && update-desktop-database -q /usr/local/share/applications 2>/dev/null || true
	exit 0
	EOF
	cp "$root/DEBIAN/postinst" "$root/DEBIAN/postrm"
	chmod 755 "$root/DEBIAN/postinst" "$root/DEBIAN/postrm"
	(cd "$root" && find . -path ./DEBIAN -prune -o -type f -printf '%P\0' | xargs -0 md5sum > DEBIAN/md5sums)

	dpkg-deb --root-owner-group -Zxz -b "$root" "$OUT/${name}_${ver}_arm64.deb" >/dev/null
	echo "== $name $ver: $(grep -v '^#' "$bld/meson-logs/install-log.txt" | grep -Evc "$EXCL") files"
	grep -i warn "$WORK/$name.shlibdeps.log" | grep -v 'no dependency information' | head -3 || true
}

G=$SRC/gnome-mobile
mkpkg myron-mesa "$MV" $SRC/mesa/build $SRC/mesa "" \
	"Mesa 27-devel (freedreno, zink, turnip) for Adreno 840 0x44050a01"
mkpkg myron-mutter-mobile "$GV" $G/mutter-mobile/_build $G/mutter-mobile \
	"mutter-common, mutter (>= 51.0)" \
	"mutter-mobile 51.1.mobile.23 with myron fix (no abort on a gesture reset after release)"
mkpkg myron-gnome-shell-mobile "$GV" $G/gnome-shell-mobile/_build $G/gnome-shell-mobile \
	"myron-mutter-mobile (= $GV), gnome-shell (>= 51.0)" \
	"GNOME Shell Mobile 51.1.mobile.23 with myron fixes (lock screen, power button, PIN entry, OSK, app grid)"
mkpkg myron-gnome-settings-daemon-mobile "$GV" $G/gnome-settings-daemon-mobile/_build $G/gnome-settings-daemon-mobile \
	"gnome-settings-daemon-common, gnome-settings-daemon (>= 51.0)" \
	"gnome-settings-daemon-mobile 51.1.mobile.23"

cat > "$OUT/README.txt" <<EOF
GNOME Shell Mobile 51.1.mobile.23 for myron, packaged $(date +%F) from the
files installed in /usr/local (exactly what was tested; not rebuilt).

Install (order handled by apt):  sudo apt install ./myron-*.deb
Remove (falls back to Debian's GNOME 51.0 + Mesa):  sudo apt remove 'myron-*'

The local source changes are in /usr/local/share/doc/<package>/.
EOF
chown -R myron:myron "$OUT"
cd "$OUT" && sha256sum *.deb > SHA256SUMS && ls -l
