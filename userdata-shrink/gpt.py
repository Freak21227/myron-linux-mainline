"""Validate a conventional GPT and reserve the tail of userdata for UniXNU."""
import struct
import uuid
import zlib
from decimal import Decimal, InvalidOperation

MIB = 1 << 20
# Backup entries through the backup header; bounds what is read and rewritten at the disk tail.
MAX_BACKUP_REGION = 2 * MIB
LINUX_DATA = uuid.UUID('0fc63daf-8483-4772-8e79-3d69d8477de4').bytes_le
EFI_SYSTEM = uuid.UUID('c12a7328-f81f-11d2-ba4b-00a0c93ec93b').bytes_le
LINUX_ROOT_ARM64 = uuid.UUID('b921b045-1df0-41c3-af44-4c6f280d3fae').bytes_le


def require(condition, message):
    if not condition:
        raise ValueError(message)


def size_bytes(value):
    try:
        size = Decimal(value) * (1 << 30)
        require(size.is_finite() and 0 < size < 1 << 63 and size % MIB == 0,
                'size must be positive GiB in whole MiB increments')
        return int(size)
    except InvalidOperation as exc:
        raise ValueError('invalid GiB size') from exc


def only_changed(old, new, allowed):
    """Fail unless old and new have equal length and differ only inside [start, end) ranges."""
    require(len(old) == len(new), 'GPT region length changed')
    mask = bytearray(len(old))
    for start, end in allowed:
        mask[start:end] = b'\1' * (end - start)
    require(all(a == b or m for a, b, m in zip(old, new, mask)), 'unexpected GPT byte change')


def header(data, sector, lba, total):
    require(sector in (512, 4096) and len(data) == sector, 'unsupported sector size or short GPT header')
    values = struct.unpack_from('<8sIIIIQQQQ16sQIII', data)
    sig, version, length, crc, reserved, here, other, first, last, guid, table, count, width, table_crc = values
    require(sig == b'EFI PART' and version == 0x10000 and length == 92 and reserved == 0,
            'unsupported GPT header')
    check = bytearray(data[:length])
    struct.pack_into('<I', check, 16, 0)
    require(zlib.crc32(check) == crc, 'GPT header CRC mismatch')
    require(here == lba and other == (total - 1 if lba == 1 else 1), 'GPT disk geometry mismatch')
    require(width == 128 and 1 <= count <= 4096, 'unsupported GPT entry geometry')
    # GPT reserves at least 16 KiB even when the header declares fewer entries.
    blocks = (max(16384, count * width) + sector - 1) // sector
    require(2 + blocks <= first <= last < total - 1 - blocks, 'GPT usable range overlaps metadata')
    if lba == 1:
        require(table == 2, 'primary GPT entries must directly follow the primary header')
    else:
        # Qualcomm UFS images place the backup entries right after the last usable LBA and
        # leave a gap before the backup header. Accept any placement strictly between the
        # usable range and the header; the gap is read and written back unchanged.
        require(last < table and table + blocks <= total - 1,
                'backup GPT entries overlap the usable range or the backup header')
        require((total - table) * sector <= MAX_BACKUP_REGION,
                'backup GPT region is implausibly large')
    require(guid != bytes(16), 'missing GPT disk GUID')
    return dict(first=first, last=last, guid=guid, table=table, count=count, blocks=blocks, crc=table_crc)


def read_gpt(read, sector, total):
    """read(lba, count) returns exact raw logical sectors, without shell output.

    The backup region spans from the backup entry array (as named by the backup header)
    through the backup header, including any gap between them.
    """
    h = header(read(1, 1), sector, 1, total)
    b = header(read(total - 1, 1), sector, total - 1, total)
    primary = read(0, 2 + h['blocks'])
    backup = read(b['table'], total - b['table'])
    return GPT(primary, backup, sector, total)


class GPT:
    def __init__(self, primary, backup, sector, total):
        self.sector, self.total = sector, total
        self.primary, self.backup = primary, backup
        h = header(primary[sector:2 * sector], sector, 1, total)
        b = header(backup[-sector:], sector, total - 1, total)
        require(len(primary) == (2 + h['blocks']) * sector and
                len(backup) == (total - b['table']) * sector, 'short GPT regions')
        # First LBA of the backup region (backup entry array); everything up to the end of
        # the disk is rewritten as one unit, with only the entries and header CRCs changed.
        self.backup_lba = b['table']
        require(all(h[k] == b[k] for k in ('first', 'last', 'guid', 'count', 'blocks', 'crc')),
                'primary and backup GPT disagree')
        require(primary[510:512] == b'\x55\xaa', 'missing protective MBR')
        mbr_types = [primary[446 + i * 16 + 4] for i in range(4)]
        require(mbr_types.count(0xee) == 1 and all(t in (0, 0xee) for t in mbr_types),
                'hybrid or missing protective MBR')
        table = primary[2 * sector:2 * sector + h['count'] * 128]
        require(table == backup[:len(table)] and zlib.crc32(table) == h['crc'], 'GPT entry CRC or copy mismatch')
        self.h, self.table, self.entries = h, table, []
        for i in range(h['count']):
            entry = table[i * 128:(i + 1) * 128]
            if entry[:16] == bytes(16):
                require(entry == bytes(128), 'nonzero unused GPT entry')
                continue
            start, end, flags = struct.unpack_from('<QQQ', entry, 32)
            name = entry[56:128].decode('utf-16-le').split('\0', 1)[0]
            require(h['first'] <= start <= end <= h['last'], 'partition outside GPT usable range')
            require(entry[16:32] != bytes(16), 'missing partition GUID')
            self.entries.append(dict(index=i + 1, name=name, start=start, end=end, flags=flags,
                                     guid=str(uuid.UUID(bytes_le=entry[16:32]))))
        ordered = sorted(self.entries, key=lambda e: e['start'])
        require(all(a['end'] < b['start'] for a, b in zip(ordered, ordered[1:])), 'overlapping partitions')
        require(len({e['guid'] for e in ordered}) == len(ordered), 'duplicate partition GUIDs')

    def layout(self):
        """Partition geometry and identities, ignoring attribute flags.

        Bootloaders rewrite A/B slot attribute bits (and therefore CRCs) on boot, so a GPT
        read after a reboot can differ byte-wise from the one written yet describe the same
        layout.
        """
        return (self.h['first'], self.h['last'], self.h['guid'], self.h['count'], self.backup_lba,
                tuple((e['index'], e['name'], e['start'], e['end'], e['guid'],
                       self.table[(e['index'] - 1) * 128:(e['index'] - 1) * 128 + 16])
                      for e in self.entries))

    def replace(self, name, parts):
        """Replace partition `name` with `parts`, packed from its start inside its old range.

        parts: [(name, type_guid_le_bytes, size_bytes or None)]; None (last only) takes the
        remaining MiB-aligned space. The first part reuses the old entry slot, the others take
        the lowest free slots. Every other entry, the MBR, reserved space and any backup gap
        stay byte-identical. Returns (primary, backup, [layout per part]).
        """
        olds = [e for e in self.entries if e['name'] == name]
        require(len(olds) == 1, f'expected exactly one {name!r} partition')
        old = olds[0]
        align = MIB // self.sector
        require(old['start'] % align == 0, 'replaced partition must start on a MiB boundary')
        require(parts, 'no replacement partitions')
        others = [e for e in self.entries if e is not old]
        taken = {e['name'].lower() for e in others}
        names = [p[0] for p in parts]
        require(len({n.lower() for n in names}) == len(names), 'duplicate new partition names')
        for n in names:
            require(n.lower() not in taken, f'partition name {n!r} already exists')
            require(n.isascii() and n.isprintable() and 0 < len(n) <= 36, f'unsupported partition name {n!r}')
        used = {e['index'] for e in others}
        free = [i for i in range(1, self.h['count'] + 1) if i not in used and i != old['index']]
        require(len(free) >= len(parts) - 1, 'not enough free GPT entries')
        indices = [old['index'], *free[:len(parts) - 1]]

        table = bytearray(self.table)
        table[(old['index'] - 1) * 128:old['index'] * 128] = bytes(128)
        pos, layout = old['start'], []
        for k, ((pname, ptype, size), index) in enumerate(zip(parts, indices)):
            require(len(ptype) == 16 and ptype != bytes(16), 'invalid partition type GUID')
            if size is None:
                require(k == len(parts) - 1, 'only the last partition may take the remaining space')
                end = (old['end'] + 1) // align * align - 1
            else:
                require(size > 0 and size % MIB == 0, 'partition sizes must be whole MiB')
                end = pos + size // self.sector - 1
            require(pos <= end <= old['end'], 'new partitions exceed the replaced range')
            entry = bytearray(128)
            entry[:16], entry[16:32] = ptype, uuid.uuid4().bytes_le
            struct.pack_into('<QQQ', entry, 32, pos, end, 0)
            label = pname.encode('utf-16-le')
            entry[56:56 + len(label)] = label
            table[(index - 1) * 128:index * 128] = entry
            layout.append(dict(index=index, name=pname, start=pos, end=end,
                               bytes=(end - pos + 1) * self.sector,
                               type=str(uuid.UUID(bytes_le=bytes(ptype)))))
            pos = end + 1

        primary, backup = bytearray(self.primary), bytearray(self.backup)
        primary[2 * self.sector:2 * self.sector + len(table)] = table
        backup[:len(table)] = table
        for region, offset in ((primary, self.sector), (backup, len(backup) - self.sector)):
            struct.pack_into('<I', region, offset + 88, zlib.crc32(table))
            struct.pack_into('<I', region, offset + 16, 0)
            struct.pack_into('<I', region, offset + 16, zlib.crc32(region[offset:offset + 92]))
        new = GPT(bytes(primary), bytes(backup), self.sector, self.total)

        s = self.sector
        changed = tuple(((i - 1) * 128, i * 128) for i in indices)
        only_changed(self.table, new.table, changed)
        only_changed(self.primary, new.primary,
                     ((s + 16, s + 20), (s + 88, s + 92), *((2 * s + a, 2 * s + b) for a, b in changed)))
        tail = len(backup) - s
        only_changed(self.backup, new.backup, ((tail + 16, tail + 20), (tail + 88, tail + 92), *changed))
        keep = lambda g: sorted((e['index'], e['name'], e['start'], e['end'], e['guid'], e['flags'])
                                for e in g.entries if e['index'] not in indices)
        require(keep(new) == keep(self) and new.backup_lba == self.backup_lba, 'unrelated GPT entry changed')
        return bytes(primary), bytes(backup), layout

    def merge(self, into, names, end=None):
        """Remove the partitions `names` that directly follow `into` and grow `into` over them.

        Undoes split() + replace(): `into` (userdata) keeps its slot, start, GUID, type and
        flags; its end becomes `end` (default: the end of the last removed partition). Only
        that end LBA, the removed entries (zeroed) and the header CRCs change.
        Returns (primary, backup, layout).
        """
        targets = [e for e in self.entries if e['name'] == into]
        require(len(targets) == 1, f'expected exactly one {into!r} partition')
        target = targets[0]
        require(names, 'nothing to remove')
        removed = []
        for n in names:
            found = [e for e in self.entries if e['name'] == n]
            require(len(found) == 1, f'expected exactly one {n!r} partition')
            removed.append(found[0])
        require(len({e['index'] for e in removed}) == len(removed), 'duplicate partitions to remove')
        last = max(e['end'] for e in removed)
        new_end = last if end is None else end
        require(last <= new_end <= self.h['last'], 'new end outside the removed range / usable area')
        require(all(e['start'] > target['end'] for e in removed), 'partitions to remove must follow ' + into)
        # nothing else may live between userdata and the new end
        span = [e for e in self.entries if e['end'] >= target['start'] and e['start'] <= new_end]
        require(sorted(e['index'] for e in span) == sorted([target['index'], *(e['index'] for e in removed)]),
                'other partitions lie inside the range to merge')

        table = bytearray(self.table)
        t = (target['index'] - 1) * 128
        struct.pack_into('<Q', table, t + 40, new_end)
        for e in removed:
            table[(e['index'] - 1) * 128:e['index'] * 128] = bytes(128)
        primary, backup = bytearray(self.primary), bytearray(self.backup)
        primary[2 * self.sector:2 * self.sector + len(table)] = table
        backup[:len(table)] = table
        for region, offset in ((primary, self.sector), (backup, len(backup) - self.sector)):
            struct.pack_into('<I', region, offset + 88, zlib.crc32(table))
            struct.pack_into('<I', region, offset + 16, 0)
            struct.pack_into('<I', region, offset + 16, zlib.crc32(region[offset:offset + 92]))
        new = GPT(bytes(primary), bytes(backup), self.sector, self.total)

        s = self.sector
        changed = ((t + 40, t + 48), *(((e['index'] - 1) * 128, e['index'] * 128) for e in removed))
        only_changed(self.table, new.table, changed)
        only_changed(self.primary, new.primary,
                     ((s + 16, s + 20), (s + 88, s + 92), *((2 * s + a, 2 * s + b) for a, b in changed)))
        tail = len(backup) - s
        only_changed(self.backup, new.backup, ((tail + 16, tail + 20), (tail + 88, tail + 92), *changed))
        gone = {e['index'] for e in removed}
        keep = lambda g: sorted((e['index'], e['name'], e['start'], e['end'], e['guid'], e['flags'])
                                for e in g.entries if e['index'] not in gone and e['index'] != target['index'])
        require(keep(new) == keep(self) and new.backup_lba == self.backup_lba, 'unrelated GPT entry changed')
        grown = next(e for e in new.entries if e['index'] == target['index'])
        require((grown['start'], grown['guid'], grown['flags']) == (target['start'], target['guid'], target['flags']),
                f'{into} identity changed')
        return bytes(primary), bytes(backup), dict(
            index=target['index'], name=into, start=target['start'], old_end=target['end'], new_end=new_end,
            old_bytes=(target['end'] - target['start'] + 1) * self.sector,
            new_bytes=(new_end - target['start'] + 1) * self.sector,
            removed=[dict(index=e['index'], name=e['name'], start=e['start'], end=e['end'],
                          bytes=(e['end'] - e['start'] + 1) * self.sector) for e in removed])

    def split(self, requested, userdata_index):
        require(requested > 0 and requested % MIB == 0, 'size must use whole MiB')
        require(not any(e['name'].lower() == 'unixnu' for e in self.entries), 'unixnu already exists; no resize performed')
        users = [e for e in self.entries if e['name'] == 'userdata']
        require(len(users) == 1 and users[0]['index'] == userdata_index, 'userdata identity does not match GPT')
        user = users[0]
        require(user['start'] * self.sector % 4096 == 0, 'userdata start must be aligned to an F2FS block')
        require(user['end'] == max(e['end'] for e in self.entries), 'userdata must be the last occupied partition')
        used = {e['index'] for e in self.entries}
        empty = next((i for i in range(1, self.h['count'] + 1) if i not in used), None)
        require(empty is not None, 'no free GPT entry')
        align = MIB // self.sector
        end = (user['end'] + 1) // align * align - 1
        start = end + 1 - requested // self.sector
        require(start > user['start'] and (start - user['start']) * self.sector >= MIB,
                'requested size leaves no usable userdata')
        table = bytearray(self.table)
        struct.pack_into('<Q', table, (userdata_index - 1) * 128 + 40, start - 1)
        entry = bytearray(128)
        entry[:16], entry[16:32] = LINUX_DATA, uuid.uuid4().bytes_le
        struct.pack_into('<QQQ', entry, 32, start, end, 0)
        entry[56:68] = 'unixnu'.encode('utf-16-le')
        table[(empty - 1) * 128:empty * 128] = entry
        primary, backup = bytearray(self.primary), bytearray(self.backup)
        primary[2 * self.sector:2 * self.sector + len(table)] = table
        backup[:len(table)] = table
        for region, offset in ((primary, self.sector), (backup, len(backup) - self.sector)):
            struct.pack_into('<I', region, offset + 88, zlib.crc32(table))
            struct.pack_into('<I', region, offset + 16, 0)
            struct.pack_into('<I', region, offset + 16, zlib.crc32(region[offset:offset + 92]))
        new = GPT(bytes(primary), bytes(backup), self.sector, self.total)
        # Defence in depth: only the userdata end LBA, the new entry, and the two headers'
        # CRC fields may differ. MBR, other entries, reserved space and any gap stay identical.
        s, n = self.sector, len(table)
        u, x = (userdata_index - 1) * 128, (empty - 1) * 128
        changed_entries = ((u + 40, u + 48), (x, x + 128))
        only_changed(self.table, new.table, changed_entries)
        only_changed(self.primary, new.primary,
                     ((s + 16, s + 20), (s + 88, s + 92), *((2 * s + a, 2 * s + b) for a, b in changed_entries)))
        tail = len(backup) - s
        only_changed(self.backup, new.backup,
                     ((tail + 16, tail + 20), (tail + 88, tail + 92), *changed_entries))
        require(new.backup_lba == self.backup_lba and n == self.h['count'] * 128, 'GPT region moved')
        return bytes(primary), bytes(backup), dict(
            userdata_index=userdata_index, unixnu_index=empty, userdata_start=user['start'],
            userdata_end=start - 1, unixnu_start=start, unixnu_end=end,
            old_userdata_bytes=(user['end'] - user['start'] + 1) * self.sector,
            new_userdata_bytes=(start - user['start']) * self.sector,
            unixnu_bytes=requested, tail_gap_bytes=(user['end'] - end) * self.sector)
