#!/usr/bin/env python3
# SPDX-License-Identifier: BSD-2-Clause-Patent
"""Offline tests for undoing the split: esp + linux -> userdata (GPT bytes)."""
import hashlib
import os
from pathlib import Path
import shlex
import shutil
import struct
import subprocess
import tempfile
import unittest
import zlib

from gpt import EFI_SYSTEM, GPT, LINUX_ROOT_ARM64, MIB
from test_dual_sys import fixture
from test_esp_linux import FAKE

HERE = Path(__file__).resolve().parent

PARTS = [('esp', EFI_SYSTEM, 512 * MIB), ('linux', LINUX_ROOT_ARM64, None)]


def installed(sector=4096, gap=4):
    """original GPT, and the GPT after partition.py split + esp_linux.py replace"""
    orig = fixture(sector, 64, gap=gap)
    p, b, _ = orig.split(8 << 30, 2)
    split = GPT(p, b, sector, orig.total)
    p, b, _ = split.replace('unixnu', PARTS)
    return orig, GPT(p, b, sector, orig.total)


def set_flags(gpt, name, flags):
    """what a bootloader does on boot: rewrite attribute bits (and the CRCs)"""
    e = next(x for x in gpt.entries if x['name'] == name)
    table = bytearray(gpt.table)
    struct.pack_into('<Q', table, (e['index'] - 1) * 128 + 48, flags)
    s = gpt.sector
    primary, backup = bytearray(gpt.primary), bytearray(gpt.backup)
    primary[2 * s:2 * s + len(table)] = table
    backup[:len(table)] = table
    for region, offset in ((primary, s), (backup, len(backup) - s)):
        struct.pack_into('<I', region, offset + 88, zlib.crc32(table))
        struct.pack_into('<I', region, offset + 16, 0)
        struct.pack_into('<I', region, offset + 16, zlib.crc32(region[offset:offset + 92]))
    return GPT(bytes(primary), bytes(backup), s, gpt.total)


class MergeTests(unittest.TestCase):
    def test_back_to_original_layout(self):
        for sector in (512, 4096):
            for gap in (0, 4, 5):   # userdata ends MiB-aligned or not
                orig, now = installed(sector, gap)
                o_user = next(e for e in orig.entries if e['name'] == 'userdata')
                p, b, layout = now.merge('userdata', ['esp', 'linux'], o_user['end'])
                new = GPT(p, b, sector, now.total)
                self.assertEqual(sorted(e['name'] for e in new.entries), ['metadata', 'userdata'])
                self.assertEqual(new.layout(), orig.layout())
                self.assertEqual(new.table, orig.table)
                self.assertEqual(p[:sector], orig.primary[:sector])                 # MBR
                self.assertEqual(b[64 * 128:-sector], orig.backup[64 * 128:-sector])  # reserved + gap
                self.assertEqual(layout['new_end'], o_user['end'])

    def test_default_end_is_end_of_linux(self):
        orig, now = installed()
        linux = next(e for e in now.entries if e['name'] == 'linux')
        p, b, layout = now.merge('userdata', ['esp', 'linux'])
        new = GPT(p, b, now.sector, now.total)
        user = next(e for e in new.entries if e['name'] == 'userdata')
        self.assertEqual(user['end'], linux['end'])
        o_user = next(e for e in orig.entries if e['name'] == 'userdata')
        self.assertLess((o_user['end'] - user['end']) * now.sector, MIB)   # at most the alignment tail

    def test_keeps_current_slot_bits(self):
        orig, now = installed()
        now = set_flags(set_flags(now, 'metadata', 0x0037000000000000), 'userdata', 0x0001000000000000)
        p, b, _ = now.merge('userdata', ['esp', 'linux'])
        new = GPT(p, b, now.sector, now.total)
        flags = {e['name']: e['flags'] for e in new.entries}
        self.assertEqual(flags, {'metadata': 0x0037000000000000, 'userdata': 0x0001000000000000})

    def test_rejections(self):
        orig, now = installed()
        with self.assertRaisesRegex(ValueError, 'exactly one'):
            now.merge('userdata', ['esp', 'missing'])
        with self.assertRaisesRegex(ValueError, 'outside'):
            now.merge('userdata', ['esp', 'linux'], now.h['last'] + 1)
        with self.assertRaisesRegex(ValueError, 'outside'):
            now.merge('userdata', ['esp'], next(e for e in now.entries if e['name'] == 'esp')['end'] - 1)
        # only esp: allowed, userdata grows up to linux
        p, b, layout = now.merge('userdata', ['esp'])
        self.assertEqual([r['name'] for r in layout['removed']], ['esp'])
        # removing only linux leaves esp between userdata and linux
        with self.assertRaisesRegex(ValueError, 'other partitions'):
            now.merge('userdata', ['linux'])
        with self.assertRaisesRegex(ValueError, 'must follow'):
            now.merge('userdata', ['metadata', 'esp', 'linux'])


CONFIRM = 'test delete esp+linux userdata 789'


class RecoveryScriptTests(unittest.TestCase):
    def run_script(self, failure='', action='apply'):
        with tempfile.TemporaryDirectory() as name:
            root = Path(name)
            (root / 'bin').mkdir()
            _, old = installed()
            p, b, _ = old.merge('userdata', ['esp', 'linux'])
            for file, data in (('gpt-primary.before', old.primary), ('gpt-backup.before', old.backup),
                               ('gpt-primary.after', p), ('gpt-backup.after', b),
                               ('disk-primary', old.primary), ('disk-backup', old.backup)):
                (root / file).write_bytes(data)
            if failure == 'stale':
                (root / 'disk-primary').write_bytes(bytes(len(old.primary)))
            # the fake tools answer: readlink -> sda35, partition start 2048, partition size 456
            values = dict(DISK='/dev/block/sda', DISK_BYTES=123, SECTOR=4096, HARDWARE_SERIAL='test',
                          USER_DEV='/dev/block/sda35', USER_START_512=2048, USER_BYTES=456,
                          ESP_DEV='/dev/block/sda36', ROOT_DEV='/dev/block/sda37',
                          BACKUP_LBA=old.backup_lba, PRIMARY_BLOCKS=len(old.primary) // 4096,
                          BACKUP_BLOCKS=len(old.backup) // 4096, CONFIRM=CONFIRM)
            (root / 'plan.env').write_text(''.join(f'{k}={shlex.quote(str(v))}\n' for k, v in values.items()))
            shutil.copyfile(HERE / 'restore_userdata.sh', root / 'restore_userdata.sh')
            for command in ('id', 'getprop', 'readlink', 'blockdev', 'cat', 'ls', 'grep', 'sha256sum', 'mkdir', 'dd', 'sync'):
                (root / 'bin' / command).write_text(FAKE)
                (root / 'bin' / command).chmod(0o700)
            files = ('plan.env', 'restore_userdata.sh', 'gpt-primary.before', 'gpt-backup.before',
                     'gpt-primary.after', 'gpt-backup.after')
            (root / 'SHA256SUMS').write_text(''.join(
                f'{hashlib.sha256((root / f).read_bytes()).hexdigest()}  {f}\n' for f in files))
            env = dict(os.environ, PATH=f"{root / 'bin'}:{os.environ['PATH']}", TEST_FAILURE=failure)
            result = subprocess.run(['sh', str(root / 'restore_userdata.sh'), action, CONFIRM],
                                    env=env, cwd=root, capture_output=True, text=True)
            disk = ((root / 'disk-primary').read_bytes(), (root / 'disk-backup').read_bytes())
            return result, (root / 'calls').read_text(), disk, (p, b)

    def test_check_does_not_write(self):
        result, calls, _, _ = self.run_script(action='check')
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertNotIn('of=/dev/', calls)

    def test_success_writes_backup_then_primary(self):
        result, calls, disk, after = self.run_script()
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertEqual(disk, after)
        self.assertLess(calls.index('dd if=gpt-backup.after of=/dev/'), calls.index('dd if=gpt-primary.after of=/dev/'))

    def test_failures_block_writes(self):
        for failure in ('stale', 'locked', 'mounted', 'holder'):
            result, calls, _, _ = self.run_script(failure)
            self.assertNotEqual(result.returncode, 0, failure)
            self.assertNotIn('of=/dev/', calls, failure)

    def test_backup_readback_failure_blocks_primary(self):
        result, calls, _, _ = self.run_script('readback')
        self.assertNotEqual(result.returncode, 0)
        self.assertNotIn('dd if=gpt-primary.after of=/dev/', calls)


if __name__ == '__main__':
    unittest.main()
