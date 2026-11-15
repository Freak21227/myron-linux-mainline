#!/usr/bin/env python3
"""Offline tests for replacing 'unixnu' with ESP + Linux root (GPT bytes and recovery script order)."""
import hashlib
import os
from pathlib import Path
import shlex
import shutil
import struct
import subprocess
import tempfile
import unittest
import uuid

from gpt import EFI_SYSTEM, GPT, LINUX_ROOT_ARM64, MIB
from test_dual_sys import fixture

HERE = Path(__file__).resolve().parent
PARTS = [('esp', EFI_SYSTEM, 512 * MIB), ('linux', LINUX_ROOT_ARM64, None)]


def with_unixnu(sector=4096, gap=4):
    base = fixture(sector, 64, gap=gap)
    p, b, _ = base.split(8 << 30, 2)
    return GPT(p, b, sector, base.total)


class ReplaceTests(unittest.TestCase):
    def test_layout_and_preservation(self):
        for sector in (512, 4096):
            old = with_unixnu(sector)
            unixnu = next(e for e in old.entries if e['name'] == 'unixnu')
            p, b, layout = old.replace('unixnu', PARTS)
            new = GPT(p, b, sector, old.total)
            esp, root = layout
            self.assertEqual(esp['index'], unixnu['index'])
            self.assertEqual((esp['start'], esp['bytes']), (unixnu['start'], 512 * MIB))
            self.assertEqual(root['start'], esp['end'] + 1)
            self.assertEqual(root['end'], unixnu['end'])  # unixnu already ends MiB-aligned
            self.assertEqual(root['start'] * sector % MIB, 0)
            self.assertEqual(esp['bytes'] + root['bytes'], (unixnu['end'] - unixnu['start'] + 1) * sector)
            types = {e['name']: new.table[(e['index'] - 1) * 128:(e['index'] - 1) * 128 + 16] for e in new.entries}
            self.assertEqual(types['esp'], EFI_SYSTEM)
            self.assertEqual(types['linux'], LINUX_ROOT_ARM64)
            self.assertNotIn('unixnu', types)
            same = lambda g: [e for e in g.entries if e['name'] in ('metadata', 'userdata')]
            self.assertEqual(same(new), same(old))
            self.assertEqual(p[:sector], old.primary[:sector])
            self.assertEqual(b[64 * 128:-sector], old.backup[64 * 128:-sector])  # reserved + gap
            self.assertEqual(new.backup_lba, old.backup_lba)

    def test_rejections(self):
        old = with_unixnu()
        with self.assertRaisesRegex(ValueError, 'exceed'):
            old.replace('unixnu', [('esp', EFI_SYSTEM, 9 << 30), ('linux', LINUX_ROOT_ARM64, None)])
        with self.assertRaisesRegex(ValueError, 'already exists'):
            old.replace('unixnu', [('userdata', EFI_SYSTEM, MIB), ('linux', LINUX_ROOT_ARM64, None)])
        with self.assertRaisesRegex(ValueError, 'exactly one'):
            old.replace('missing', PARTS)
        with self.assertRaisesRegex(ValueError, 'only the last'):
            old.replace('unixnu', [('esp', EFI_SYSTEM, None), ('linux', LINUX_ROOT_ARM64, MIB)])
        with self.assertRaisesRegex(ValueError, 'whole MiB'):
            old.replace('unixnu', [('esp', EFI_SYSTEM, MIB + 1), ('linux', LINUX_ROOT_ARM64, None)])
        with self.assertRaisesRegex(ValueError, 'duplicate'):
            old.replace('unixnu', [('esp', EFI_SYSTEM, MIB), ('ESP', LINUX_ROOT_ARM64, None)])


FAKE = '''#!/usr/bin/env python3
import hashlib, os, pathlib, sys
cmd = pathlib.Path(sys.argv[0]).name
args = sys.argv[1:]
failure = os.environ.get('TEST_FAILURE', '')
with open('calls', 'a') as log: log.write(cmd + ' ' + ' '.join(args) + '\\n')
if cmd == 'id': print('0')
elif cmd == 'getprop': print({'ro.twrp.version': 'test', 'ro.serialno': 'test'}.get(args[0], ''))
elif cmd == 'readlink': print('/dev/block/sda35')
elif cmd == 'blockdev':
    if args[0] == '--flushbufs': sys.exit(0)
    print(4096 if args[0] == '--getss' else (123 if args[1].endswith('sda') else 456))
elif cmd == 'cat': print('2048')
elif cmd == 'ls': print('dm-1' if failure == 'holder' else '', end='')
elif cmd == 'grep': sys.exit(0 if failure == 'mounted' else 1)
elif cmd == 'sha256sum':
    for line in pathlib.Path(args[-1]).read_text().splitlines():
        digest, name = line.split('  ', 1)
        if hashlib.sha256(pathlib.Path(name).read_bytes()).hexdigest() != digest: sys.exit(1)
elif cmd == 'mkdir':
    if failure == 'locked': sys.exit(1)
elif cmd == 'dd':
    opts = dict(arg.split('=', 1) for arg in args)
    if opts['if'].startswith('/dev/'):
        source = 'disk-backup' if 'skip' in opts else 'disk-primary'
        pathlib.Path(opts['of']).write_bytes(pathlib.Path(source).read_bytes())
    else:
        target = 'disk-backup' if 'seek' in opts else 'disk-primary'
        data = pathlib.Path(opts['if']).read_bytes()
        if failure == 'readback' and target == 'disk-backup': data = bytes(len(data))
        pathlib.Path(target).write_bytes(data)
'''


class RecoveryScriptTests(unittest.TestCase):
    def run_script(self, failure='', action='apply'):
        with tempfile.TemporaryDirectory() as name:
            root = Path(name)
            (root / 'bin').mkdir()
            old = with_unixnu()
            p, b, _ = old.replace('unixnu', PARTS)
            for file, data in (('gpt-primary.before', old.primary), ('gpt-backup.before', old.backup),
                               ('gpt-primary.after', p), ('gpt-backup.after', b),
                               ('disk-primary', old.primary), ('disk-backup', old.backup)):
                (root / file).write_bytes(data)
            if failure == 'stale':
                (root / 'disk-primary').write_bytes(bytes(len(old.primary)))
            values = dict(DISK='/dev/block/sda', DISK_BYTES=123, SECTOR=4096, HARDWARE_SERIAL='test',
                          OLD_NAME='unixnu', OLD_DEV='/dev/block/sda35', OLD_START_512=2048, OLD_BYTES=456,
                          BACKUP_LBA=old.backup_lba, PRIMARY_BLOCKS=len(old.primary) // 4096,
                          BACKUP_BLOCKS=len(old.backup) // 4096, CONFIRM='test esp+linux 456')
            (root / 'plan.env').write_text(''.join(f'{k}={shlex.quote(str(v))}\n' for k, v in values.items()))
            shutil.copyfile(HERE / 'esp_linux.sh', root / 'esp_linux.sh')
            for command in ('id', 'getprop', 'readlink', 'blockdev', 'cat', 'ls', 'grep', 'sha256sum', 'mkdir', 'dd', 'sync'):
                (root / 'bin' / command).write_text(FAKE)
                (root / 'bin' / command).chmod(0o700)
            files = ('plan.env', 'esp_linux.sh', 'gpt-primary.before', 'gpt-backup.before',
                     'gpt-primary.after', 'gpt-backup.after')
            (root / 'SHA256SUMS').write_text(''.join(
                f'{hashlib.sha256((root / f).read_bytes()).hexdigest()}  {f}\n' for f in files))
            env = dict(os.environ, PATH=f"{root / 'bin'}:{os.environ['PATH']}", TEST_FAILURE=failure)
            result = subprocess.run(['sh', str(root / 'esp_linux.sh'), action, 'test esp+linux 456'],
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
