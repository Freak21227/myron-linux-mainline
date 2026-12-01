#!/usr/bin/env python3
# SPDX-License-Identifier: GPL-2.0
"""Read-only helpers for the Android partitions of the POCO F8 Ultra (myron).

Nothing here ever opens a block device for writing.

  androidparts.py slot
      Print the active Android A/B slot ("a" or "b"), from the GPT attributes
      of boot_a / boot_b (Qualcomm layout: bit 50 = active).
  androidparts.py lp-list SUPER SLOT
      List the logical partitions in SUPER's metadata for SLOT.
  androidparts.py lp-extract SUPER SLOT NAME OUT
      Copy logical partition NAME (e.g. vendor_b) out of SUPER into the file
      OUT, using the metadata of SLOT.
  androidparts.py squash MDT OUT
      Join a split firmware image (NAME.mdt + NAME.bNN) into one ELF, like
      pil-squasher.
"""
import os
import re
import stat
import struct
import sys

LP_RESERVED = 4096
LP_GEOMETRY_SIZE = 4096
LP_GEOMETRY_MAGIC = 0x616C4467
LP_HEADER_MAGIC = 0x414C5030
LP_TARGET_TYPE_LINEAR = 0
SECTOR = 512

QCOM_AB_ACTIVE = 1 << 50
QCOM_AB_UNBOOTABLE = 1 << 55


def die(msg):
    print('androidparts: ' + msg, file=sys.stderr)
    sys.exit(1)


def open_ro(path):
    # O_RDONLY only; never O_RDWR
    return os.fdopen(os.open(path, os.O_RDONLY | getattr(os, 'O_CLOEXEC', 0)), 'rb', buffering=0)


def pread(f, off, size):
    f.seek(off)
    data = b''
    while len(data) < size:
        chunk = f.read(size - len(data))
        if not chunk:
            die(f'short read at {off}')
        data += chunk
    return data


# --- GPT: active slot -------------------------------------------------------

def gpt_attributes(label):
    link = '/dev/disk/by-partlabel/' + label
    if not os.path.exists(link):
        return None
    part = os.path.realpath(link)
    if not stat.S_ISBLK(os.stat(part).st_mode):
        die(f'{part} is not a block device')
    name = os.path.basename(part)
    sysdir = os.path.realpath('/sys/class/block/' + name)
    with open(os.path.join(sysdir, 'partition')) as f:
        number = int(f.read())
    disk = os.path.basename(os.path.dirname(sysdir))
    with open(f'/sys/block/{disk}/queue/logical_block_size') as f:
        lbs = int(f.read())
    return gpt_entry_attributes('/dev/' + disk, lbs, number, label)


def gpt_entry_attributes(disk, lbs, number, label):
    with open_ro(disk) as d:
        hdr = pread(d, lbs, 92)
        if hdr[:8] != b'EFI PART':
            die(f'{disk}: no GPT header')
        entries_lba, count, esize = struct.unpack_from('<QII', hdr, 72)
        if not 1 <= number <= count:
            die(f'{label}: partition {number} outside the GPT')
        entry = pread(d, entries_lba * lbs + (number - 1) * esize, esize)
    pname = entry[56:128].decode('utf-16-le').rstrip('\0')
    if pname != label:
        die(f'GPT entry {number} on {disk} is "{pname}", expected "{label}"')
    return struct.unpack_from('<Q', entry, 48)[0]


def cmd_slot():
    active = []
    for s in 'ab':
        attrs = gpt_attributes('boot_' + s)
        if attrs is None:
            die('no boot_' + s + ' partition: not an A/B device?')
        if attrs & QCOM_AB_ACTIVE and not attrs & QCOM_AB_UNBOOTABLE:
            active.append(s)
    if len(active) != 1:
        die('cannot tell the active slot (active: %s); set MYRON_SLOT=a or b' % (active or 'none'))
    print(active[0])


# --- super: logical partitions ----------------------------------------------

def lp_read(f, slot):
    geo = pread(f, LP_RESERVED, 52)
    magic, = struct.unpack_from('<I', geo, 0)
    if magic != LP_GEOMETRY_MAGIC:
        die('no LP geometry in super')
    meta_max, slots, _lbs = struct.unpack_from('<III', geo, 40)
    index = 'ab'.index(slot)
    if index >= slots:
        die(f'super has {slots} metadata slot(s), no slot {slot}')
    base = LP_RESERVED + 2 * LP_GEOMETRY_SIZE + index * meta_max
    hdr = pread(f, base, 128)
    hmagic, major, _minor, hsize = struct.unpack_from('<IHHI', hdr, 0)
    if hmagic != LP_HEADER_MAGIC or major != 10:
        die(f'bad LP metadata header in slot {slot}')
    tsize, = struct.unpack_from('<I', hdr, 44)
    descs = [struct.unpack_from('<III', hdr, 80 + 12 * i) for i in range(4)]
    tables = pread(f, base + hsize, tsize)

    def table(i):
        off, n, sz = descs[i]
        return [tables[off + k * sz: off + (k + 1) * sz] for k in range(n)]

    parts, exts = table(0), table(1)
    out = {}
    for p in parts:
        name = p[:36].rstrip(b'\0').decode()
        _attr, first, n, _grp = struct.unpack_from('<IIII', p, 36)
        out[name] = [struct.unpack_from('<QIQI', x, 0) for x in exts[first:first + n]]
    return out


def device_size(f):
    f.seek(0, os.SEEK_END)
    return f.tell()


def cmd_lp_list(super_dev, slot):
    with open_ro(super_dev) as f:
        for name, exts in lp_read(f, slot).items():
            size = sum(e[0] for e in exts) * SECTOR
            print(f'{name:24s} {size:12d} extents={len(exts)}')


def cmd_lp_extract(super_dev, slot, name, dst):
    if not name.endswith('_' + slot):
        die(f'{name} is not a slot-{slot} partition')
    with open_ro(super_dev) as f:
        parts = lp_read(f, slot)
        if name not in parts:
            die(f'{name} not in the slot-{slot} metadata')
        end = device_size(f)
        exts = parts[name]
        if not exts:
            die(f'{name} is empty')
        for nsec, ttype, tdata, tsrc in exts:
            if ttype != LP_TARGET_TYPE_LINEAR or tsrc != 0:
                die(f'{name}: unsupported extent (type {ttype}, source {tsrc})')
            if (tdata + nsec) * SECTOR > end:
                die(f'{name}: extent beyond the end of super')
        tmp = dst + '.part'
        with open(tmp, 'wb') as o:
            for nsec, _t, tdata, _s in exts:
                f.seek(tdata * SECTOR)
                left = nsec * SECTOR
                while left:
                    buf = f.read(min(left, 4 << 20))
                    if not buf:
                        die('short read from super')
                    o.write(buf)
                    left -= len(buf)
        os.rename(tmp, dst)


# --- split firmware images --------------------------------------------------

def cmd_squash(mdt, dst):
    m = re.fullmatch(r'(.*)\.mdt', mdt, re.IGNORECASE)
    if not m:
        die(mdt + ': not a .mdt file')
    base = m.group(1)
    data = open(mdt, 'rb').read()
    if data[:4] != b'\x7fELF':
        die(mdt + ': not an ELF file')
    is64 = data[4] == 2
    if is64:
        phoff, = struct.unpack_from('<Q', data, 32)
        phentsize, phnum = struct.unpack_from('<HH', data, 54)
    else:
        phoff, = struct.unpack_from('<I', data, 28)
        phentsize, phnum = struct.unpack_from('<HH', data, 42)
    segs = []
    for i in range(phnum):
        o = phoff + i * phentsize
        if is64:
            _t, _fl, off, _va, _pa, filesz = struct.unpack_from('<IIQQQQ', data, o)
        else:
            _t, off, _va, _pa, filesz = struct.unpack_from('<IIIII', data, o)
        segs.append((i, off, filesz))
    size = max([off + sz for _i, off, sz in segs] + [phoff + phnum * phentsize])
    out = bytearray(size)
    out[:len(data)] = data[:size]
    for i, off, sz in segs:
        if not sz:
            continue
        part = None
        for cand in (f'{base}.b{i:02d}', f'{base}.B{i:02d}'):
            if os.path.exists(cand):
                part = open(cand, 'rb').read()
                break
        if part is None:
            # the hash segment can live in the .mdt itself
            if off + sz <= len(data):
                continue
            die(f'missing segment {i} of {mdt}')
        if len(part) != sz:
            die(f'segment {i} of {mdt}: {len(part)} bytes, expected {sz}')
        out[off:off + sz] = part
    tmp = dst + '.part'
    with open(tmp, 'wb') as o:
        o.write(out)
    os.rename(tmp, dst)


def main(argv):
    if len(argv) >= 4 and argv[1] in ('lp-list', 'lp-extract') and argv[3] not in ('a', 'b'):
        die('SLOT must be a or b')
    if len(argv) == 2 and argv[1] == 'slot':
        cmd_slot()
    elif len(argv) == 4 and argv[1] == 'lp-list':
        cmd_lp_list(argv[2], argv[3])
    elif len(argv) == 6 and argv[1] == 'lp-extract':
        cmd_lp_extract(*argv[2:])
    elif len(argv) == 4 and argv[1] == 'squash':
        cmd_squash(argv[2], argv[3])
    else:
        print(__doc__, file=sys.stderr)
        sys.exit(2)


if __name__ == '__main__':
    main(sys.argv)
