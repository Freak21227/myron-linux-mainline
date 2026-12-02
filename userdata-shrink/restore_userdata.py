#!/usr/bin/env python3
# SPDX-License-Identifier: BSD-2-Clause-Patent
"""Undo the split: delete the 'esp' and 'linux' partitions and give their space back to userdata.

plan   - read-only: compute the new GPT from the CURRENT one, store a host bundle, upload it
         to recovery RAM, check.
apply  - write the GPT (backup first, then primary, each read back). No filesystem writes:
         everything on esp and linux is lost with the partition entries, userdata's F2FS
         keeps its smaller size until it is formatted (TWRP: Wipe > Format Data).

The new GPT is made from the current one (not the saved original), so A/B slot bits that the
bootloader changed since the split stay as they are. With --original DIR (the bundle of
`partition.py apply`) userdata gets exactly its original end LBA back.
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

from gpt import GPT, require
from partition import ADB, identity, show, snapshot
from esp_linux import kernel_range, partition_dev, unused

HERE = Path(__file__).resolve().parent


def original_end(bundle, gpt):
    """userdata's end LBA in the GPT saved before the split (partition.py bundle)."""
    root = Path(bundle).resolve()
    old = GPT((root / 'gpt-primary.before').read_bytes(), (root / 'gpt-backup.before').read_bytes(),
              gpt.sector, gpt.total)
    users = [e for e in old.entries if e['name'] == 'userdata']
    require(len(users) == 1, 'no userdata in the saved original GPT')
    now = next(e for e in gpt.entries if e['name'] == 'userdata')
    require((users[0]['start'], users[0]['guid'], users[0]['index']) == (now['start'], now['guid'], now['index']),
            'the saved original GPT is from another userdata (wrong bundle or device?)')
    return users[0]['end']


def plan(adb, args, info, gpt):
    require(args.output, 'plan/apply requires --output')
    names = [args.esp_name, args.root_name]
    end = original_end(args.original, gpt) if args.original else None
    primary, backup, layout = gpt.merge('userdata', names, end)

    devs = {}
    for r in layout['removed']:
        dev = partition_dev(adb, r['name'])
        require(kernel_range(adb, dev) == (r['start'] * info['sector'], r['bytes']),
                f"kernel view of {r['name']} differs from the GPT")
        unused(adb, dev)
        devs[r['name']] = dev
    user_dev = partition_dev(adb, 'userdata')
    require(kernel_range(adb, user_dev) == (layout['start'] * info['sector'], layout['old_bytes']),
            'kernel view of userdata differs from the GPT')

    output = Path(args.output).resolve()
    output.mkdir(parents=True, exist_ok=False)
    for name, data in (('gpt-primary.before', gpt.primary), ('gpt-backup.before', gpt.backup),
                       ('gpt-primary.after', primary), ('gpt-backup.after', backup)):
        (output / name).write_bytes(data)
    shutil.copyfile(HERE / 'restore_userdata.sh', output / 'restore_userdata.sh')
    variables = dict(DISK=info['disk'], DISK_BYTES=info['total_bytes'], SECTOR=info['sector'],
                     HARDWARE_SERIAL=info['hardware_serial'],
                     USER_DEV=user_dev, USER_START_512=layout['start'] * info['sector'] // 512,
                     USER_BYTES=layout['old_bytes'],
                     ESP_DEV=devs[args.esp_name], ROOT_DEV=devs[args.root_name],
                     BACKUP_LBA=gpt.backup_lba, PRIMARY_BLOCKS=len(gpt.primary) // gpt.sector,
                     BACKUP_BLOCKS=len(gpt.backup) // gpt.sector,
                     CONFIRM=f"{adb.serial} delete {'+'.join(names)} userdata {layout['new_bytes']}")
    (output / 'plan.env').write_text(''.join(f'{k}={shlex.quote(str(v))}\n' for k, v in variables.items()),
                                   encoding='utf-8', newline='\n')
    (output / 'plan.json').write_text(json.dumps(dict(identity=info, layout=layout), indent=2) + '\n',
                                    encoding='utf-8', newline='\n')
    files = sorted(p for p in output.iterdir() if p.is_file())
    (output / 'SHA256SUMS').write_text(''.join(f'{hashlib.sha256(p.read_bytes()).hexdigest()}  {p.name}\n'
                                               for p in files), encoding='utf-8', newline='\n')
    remote = '/tmp/restore-userdata-' + uuid.uuid4().hex
    adb.shell(f'mkdir -m 700 {remote}')
    for path in [*files, output / 'SHA256SUMS']:
        adb.push(path, remote + '/' + path.name)

    gib = 1 << 30
    for r in layout['removed']:
        print(f"DELETE #{r['index']:<3} {r['name']:8} {devs[r['name']]}  LBA {r['start']}..{r['end']}  "
              f"{r['bytes'] / gib:.3f} GiB  (its contents are lost)")
    print(f"GROW   #{layout['index']:<3} userdata  LBA {layout['start']}..{layout['old_end']} -> ..{layout['new_end']}  "
          f"{layout['old_bytes'] / gib:.3f} -> {layout['new_bytes'] / gib:.3f} GiB"
          + ('' if args.original else '  (no --original: up to the end of linux)'))
    print(f'Host bundle: {output}\nRecovery bundle: {remote}')
    adb.run('shell', f'sh {remote}/restore_userdata.sh check')
    if args.command == 'plan':
        print('Plan only. No partition-table writes performed.')
        return
    confirmation = input(f"Type exactly: {variables['CONFIRM']}\n> ")
    require(confirmation == variables['CONFIRM'], 'confirmation did not match; nothing written')
    with (output / 'apply.log').open('w') as log:
        process = subprocess.Popen([adb.executable, '-s', adb.serial, 'shell',
                                    f'sh {remote}/restore_userdata.sh apply {shlex.quote(confirmation)}'],
                                   stdin=subprocess.DEVNULL, stdout=subprocess.PIPE,
                                   stderr=subprocess.STDOUT, text=True)
        for line in process.stdout:
            print(line, end='', flush=True)
            log.write(line)
        require(process.wait() == 0, 'recovery stopped; keep this bundle and inspect apply.log before rebooting')
    current = snapshot(adb, info)
    require(current.primary == primary and current.backup == backup, 'post-write GPT readback mismatch; do not reboot')
    print('GPT readback passed. Reboot into recovery, then: Wipe > Format Data (type yes).')


def main():
    parser = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    parser.add_argument('command', choices=('plan', 'apply'))
    parser.add_argument('--adb', default='adb')
    parser.add_argument('--serial')
    parser.add_argument('--output', help='new host directory for the bundle')
    parser.add_argument('--original', help='bundle folder of the original partition.py apply (gpt-*.before)')
    parser.add_argument('--esp-name', default='esp')
    parser.add_argument('--root-name', default='linux')
    args = parser.parse_args()
    try:
        adb = ADB(args.adb, args.serial)
        info = identity(adb)
        gpt = snapshot(adb, info)
        show(info, gpt)
        plan(adb, args, info, gpt)
    except (ValueError, OSError, subprocess.CalledProcessError, EOFError, KeyError, StopIteration) as exc:
        print(f'STOP: {exc}', file=sys.stderr)
        return 1
    return 0


if __name__ == '__main__':
    sys.exit(main())
