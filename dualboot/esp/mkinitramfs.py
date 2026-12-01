#!/usr/bin/env python3
# SPDX-License-Identifier: GPL-2.0
"""Build /Boot/initramfs.img for the myron ESP (no root needed).

Contents: the busybox /init from this directory, a static aarch64 busybox,
/dev/console + /dev/null, and optionally:
  --firmware DIR  copied to /lib/firmware. Put there what must load before
                  the root file system is mounted:
                    qcom/gen80200_sqe.fw, qcom/gen80200_gmu.bin, qcom/gen80200_aqe.fw
                    qcom/kaanapali/xiaomi/myron/gen80200_zap.mbn
                    qcom/kaanapali/xiaomi/myron/adsp.mbn, adsp_dtb.mbn
                  (myron-setup's "firmware" step writes them to
                  /usr/lib/firmware on the phone; see firmware/README.md)
  --overlay DIR   any other tree merged on top (e.g. plymouth-overlay.sh output)

usage: python3 -I mkinitramfs.py --busybox busybox-static -o initramfs.img \\
           [--firmware DIR] [--overlay DIR]...

A static aarch64 busybox: Debian's busybox-static package (arm64), file
bin/busybox inside the .deb.
"""
import argparse
import gzip
import os
from pathlib import Path
import stat
import sys

HERE = Path(__file__).resolve().parent


class Cpio:
    """newc writer; everything is owned by root."""

    def __init__(self):
        self.out = bytearray()
        self.ino = 1
        self.seen = set()

    def _entry(self, name, mode, data=b'', rdev=(0, 0)):
        if name in self.seen:
            sys.exit(f'duplicate path in initramfs: {name}')
        self.seen.add(name)
        fields = [self.ino, mode, 0, 0, 1, 0, len(data), 0, 0, rdev[0], rdev[1], len(name) + 1, 0]
        self.ino += 1
        hdr = b'070701' + b''.join(b'%08X' % f for f in fields)
        self.out += hdr + name.encode() + b'\0'
        self.out += b'\0' * (-len(self.out) % 4)
        self.out += data
        self.out += b'\0' * (-len(self.out) % 4)

    def dir(self, name, mode=0o755):
        parts = name.split('/')
        for i in range(1, len(parts) + 1):
            p = '/'.join(parts[:i])
            if p not in self.seen:
                self._entry(p, stat.S_IFDIR | (mode if i == len(parts) else 0o755))

    def file(self, name, data, mode=0o644):
        if '/' in name:
            self.dir(os.path.dirname(name))
        self._entry(name, stat.S_IFREG | mode, data)

    def symlink(self, name, target):
        self._entry(name, stat.S_IFLNK | 0o777, target.encode())

    def chardev(self, name, mode, major, minor):
        self._entry(name, stat.S_IFCHR | mode, rdev=(major, minor))

    def tree(self, src, dest=''):
        """Add the tree under src at dest ('' = the root); existing dirs are merged."""
        src = Path(src)
        for path in sorted(src.rglob('*')):
            rel = path.relative_to(src).as_posix()
            rel = f'{dest}/{rel}' if dest else rel
            parent = os.path.dirname(rel)
            if parent:
                self.dir(parent)
            if path.is_symlink():
                self.symlink(rel, os.readlink(path))
            elif path.is_dir():
                self.dir(rel)
            elif path.is_file():
                self.file(rel, path.read_bytes(), path.stat().st_mode & 0o777)

    def finish(self):
        self._entry('TRAILER!!!', 0)
        return bytes(self.out)


def main():
    ap = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    ap.add_argument('--busybox', required=True, help='static aarch64 busybox binary')
    ap.add_argument('--firmware', help='tree copied to /lib/firmware')
    ap.add_argument('--overlay', action='append', default=[], help='tree merged into /')
    ap.add_argument('--init', default=HERE / 'init')
    ap.add_argument('-o', '--output', required=True)
    a = ap.parse_args()

    bb = Path(a.busybox).read_bytes()
    if bb[:4] != b'\x7fELF' or int.from_bytes(bb[18:20], 'little') != 183:
        sys.exit('--busybox is not an aarch64 ELF binary')
    if b'/lib/ld-linux-aarch64.so' in bb[:4096]:
        sys.exit('--busybox is dynamically linked; use a static build (busybox-static)')

    c = Cpio()
    for d in ('bin', 'dev', 'proc', 'sys', 'mnt', 'etc', 'run', 'lib/firmware'):
        c.dir(d)
    c.dir('tmp', 0o1777)
    c.chardev('dev/console', 0o600, 5, 1)
    c.chardev('dev/null', 0o666, 1, 3)
    c.file('init', Path(a.init).read_bytes(), 0o755)
    c.file('bin/busybox', bb, 0o755)
    c.symlink('bin/sh', 'busybox')
    if a.firmware:
        c.tree(a.firmware, 'lib/firmware')
    for o in a.overlay:
        c.tree(o)

    data = gzip.compress(c.finish(), compresslevel=9, mtime=0)
    Path(a.output).write_bytes(data)
    print(f'{a.output}: {len(data)} bytes, {c.ino - 2} entries')


if __name__ == '__main__':
    main()
