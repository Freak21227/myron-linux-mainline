#!/usr/bin/env python3
"""Replace the empty 'unixnu' partition with a FAT32 ESP and an ext4 Linux root partition.

plan   - read-only: compute the new GPT, store a host bundle, upload it to recovery RAM, check.
apply  - write the GPT (backup first, then primary, each read back). No filesystem writes.
format - after a reboot into recovery: verify the GPT/kernel view, then mkfs both partitions.
"""
import argparse
import hashlib
import json
from pathlib import Path
import shlex
import shutil
import subprocess
import sys
import uuid

from gpt import EFI_SYSTEM, GPT, LINUX_ROOT_ARM64, MIB, require
from partition import ADB, block_path, identity, show, snapshot

HERE = Path(__file__).resolve().parent
OLD_NAME = 'unixnu'


def partition_dev(adb, name):
    return block_path(adb.shell(f'readlink -f /dev/block/by-name/{name}'))


def kernel_range(adb, dev):
    node = Path(dev).name
    start = int(adb.shell(f'cat /sys/class/block/{node}/start')) * 512
    size = int(adb.shell(f'blockdev --getsize64 {dev}'))
    return start, size


def unused(adb, dev):
    node = Path(dev).name
    require(adb.shell(f'grep -c "^{dev} " /proc/mounts || true') == '0', f'{dev} is mounted')
    require(adb.shell(f'ls /sys/class/block/{node}/holders') == '', f'{dev} is used by a mapping')


def plan(adb, args, info, gpt):
    require(args.output, 'plan/apply requires --output')
    parts = [(args.esp_name, EFI_SYSTEM, args.esp_mib * MIB), (args.root_name, LINUX_ROOT_ARM64, None)]
    primary, backup, layout = gpt.replace(OLD_NAME, parts)
    old = next(e for e in gpt.entries if e['name'] == OLD_NAME)
    old_dev = partition_dev(adb, OLD_NAME)
    old_start, old_bytes = kernel_range(adb, old_dev)
    require(old_start == old['start'] * info['sector'] and
            old_bytes == (old['end'] - old['start'] + 1) * info['sector'], 'kernel view of unixnu differs from GPT')
    unused(adb, old_dev)

    output = Path(args.output).resolve()
    output.mkdir(parents=True, exist_ok=False)
    for name, data in (('gpt-primary.before', gpt.primary), ('gpt-backup.before', gpt.backup),
                       ('gpt-primary.after', primary), ('gpt-backup.after', backup)):
        (output / name).write_bytes(data)
    shutil.copyfile(HERE / 'esp_linux.sh', output / 'esp_linux.sh')
    variables = dict(DISK=info['disk'], DISK_BYTES=info['total_bytes'], SECTOR=info['sector'],
                     HARDWARE_SERIAL=info['hardware_serial'],
                     OLD_NAME=OLD_NAME, OLD_DEV=old_dev, OLD_START_512=old_start // 512, OLD_BYTES=old_bytes,
                     BACKUP_LBA=gpt.backup_lba, PRIMARY_BLOCKS=len(gpt.primary) // gpt.sector,
                     BACKUP_BLOCKS=len(gpt.backup) // gpt.sector,
                     CONFIRM=f"{adb.serial} {args.esp_name}+{args.root_name} {old_bytes}")
    (output / 'plan.env').write_text(''.join(f'{k}={shlex.quote(str(v))}\n' for k, v in variables.items()),
                                   encoding='utf-8', newline='\n')
    (output / 'plan.json').write_text(json.dumps(dict(identity=info, replaced=old, layout=layout), indent=2) + '\n',
                                    encoding='utf-8', newline='\n')
    files = sorted(p for p in output.iterdir() if p.is_file())
    (output / 'SHA256SUMS').write_text(''.join(f'{hashlib.sha256(p.read_bytes()).hexdigest()}  {p.name}\n'
                                               for p in files), encoding='utf-8', newline='\n')
    remote = '/tmp/esp-linux-' + uuid.uuid4().hex
    adb.shell(f'mkdir -m 700 {remote}')
    for path in [*files, output / 'SHA256SUMS']:
        adb.push(path, remote + '/' + path.name)

    print(f'\nReplacing {OLD_NAME} ({old_dev}, LBA {old["start"]}..{old["end"]}, {old_bytes / (1 << 30):.3f} GiB):')
    for p in layout:
        print(f"  #{p['index']:<3} {p['name']:8} LBA {p['start']}..{p['end']}  {p['bytes'] / MIB:.0f} MiB  type {p['type']}")
    print(f'Host bundle: {output}\nRecovery bundle: {remote}')
    adb.run('shell', f'sh {remote}/esp_linux.sh check')
    if args.command == 'plan':
        print('Plan only. No partition-table writes performed.')
        return
    confirmation = input(f"Type exactly: {variables['CONFIRM']}\n> ")
    require(confirmation == variables['CONFIRM'], 'confirmation did not match; nothing written')
    with (output / 'apply.log').open('w') as log:
        process = subprocess.Popen([adb.executable, '-s', adb.serial, 'shell',
                                    f'sh {remote}/esp_linux.sh apply {shlex.quote(confirmation)}'],
                                   stdin=subprocess.DEVNULL, stdout=subprocess.PIPE,
                                   stderr=subprocess.STDOUT, text=True)
        for line in process.stdout:
            print(line, end='', flush=True)
            log.write(line)
        require(process.wait() == 0, 'recovery stopped; keep this bundle and inspect apply.log before rebooting')
    current = snapshot(adb, info)
    require(current.primary == primary and current.backup == backup, 'post-write GPT readback mismatch; do not reboot')
    print('GPT readback passed. Reboot into recovery, then run: format --plan', output / 'plan.json')


def format_parts(adb, args, info, gpt):
    require(args.plan, 'format requires --plan')
    root = Path(args.plan).resolve().parent
    saved = json.loads(Path(args.plan).read_text(encoding='utf-8'))
    require(all(info[k] == saved['identity'][k] for k in ('hardware_serial', 'disk', 'sector', 'total_bytes')),
            'device does not match the saved plan')
    planned = GPT((root / 'gpt-primary.after').read_bytes(), (root / 'gpt-backup.after').read_bytes(),
                  gpt.sector, gpt.total)
    require(gpt.layout() == planned.layout(), 'GPT layout differs from the applied plan')
    targets = []
    for p in saved['layout']:
        dev = partition_dev(adb, p['name'])
        require(int(adb.shell(f'cat /sys/class/block/{Path(dev).name}/partition')) == p['index'],
                f"{p['name']} entry index differs")
        require(kernel_range(adb, dev) == (p['start'] * info['sector'], p['bytes']),
                'kernel partition view is stale or incorrect; reboot into recovery')
        unused(adb, dev)
        targets.append((p, dev))
    esp, root_part = targets
    commands = [f"mkfs.fat -F 32 -n ESP {esp[1]}",
                f"mke2fs -F -t ext4 -L {shlex.quote(args.root_label)} {root_part[1]}"]
    print('Will run in recovery:\n  ' + '\n  '.join(commands))
    confirmation = f"{adb.serial} format {esp[0]['name']}+{root_part[0]['name']}"
    answer = input(f'Type exactly: {confirmation}\n> ')
    require(answer == confirmation, 'confirmation did not match; nothing formatted')
    for command in commands:
        print('$', command, flush=True)
        adb.run('shell', command)
    print(adb.shell(f'fsck.fat -n {esp[1]} 2>&1; echo rc=$?'))
    print(adb.shell(f'e2fsck -fn {root_part[1]} 2>&1; echo rc=$?'))
    print('Formatted. ESP and Linux root are ready.')


def main():
    parser = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    parser.add_argument('command', choices=('plan', 'apply', 'format'))
    parser.add_argument('--adb', default='adb')
    parser.add_argument('--serial')
    parser.add_argument('--output', help='new host directory for the bundle (plan/apply)')
    parser.add_argument('--plan', help='plan.json of a completed apply (format)')
    parser.add_argument('--esp-mib', type=int, default=512)
    parser.add_argument('--esp-name', default='esp')
    parser.add_argument('--root-name', default='linux')
    parser.add_argument('--root-label', default='myron-root',
                        help='ext4 label; the myron initramfs only mounts a root with this label')
    args = parser.parse_args()
    try:
        adb = ADB(args.adb, args.serial)
        info = identity(adb)
        gpt = snapshot(adb, info)
        show(info, gpt)
        if args.command == 'format':
            format_parts(adb, args, info, gpt)
        else:
            plan(adb, args, info, gpt)
    except (ValueError, OSError, subprocess.CalledProcessError, EOFError, KeyError, StopIteration) as exc:
        print(f'STOP: {exc}', file=sys.stderr)
        return 1
    return 0


if __name__ == '__main__':
    sys.exit(main())
