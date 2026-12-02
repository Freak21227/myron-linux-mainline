# userdata-shrink

Makes room for Linux without wiping Android: shrinks the `userdata` F2FS
and creates the `esp` (FAT32) and `linux` (ext4) partitions. Based on
UniXNU dual_sys; runs on the PC and drives a rooted TWRP/YARP over adb.

| Step | Command | Writes |
|---|---|---|
| look | `partition.py inspect` | nothing |
| plan the split | `partition.py plan --size-gib N --helper prebuilt/f2fs-shrink-aarch64 --output DIR` | nothing (host files + recovery RAM) |
| split | `partition.py apply ...same args, new --output DIR` | F2FS resize, then GPT |
| check | `partition.py verify --plan DIR/plan.json` (reboot to TWRP, decrypt first) | nothing |
| plan ESP + root | `esp_linux.py plan --output DIR` | nothing |
| create | `esp_linux.py apply --output DIR` | GPT only |
| format | `esp_linux.py format --plan DIR/plan.json` (after a reboot to TWRP) | `mkfs.fat` on esp, `mke2fs` on linux |

Every write step asks you to type an exact confirmation that names the
device serial and sizes. Before writing, the recovery-side scripts check
that the device, disk size, sector size, partition paths and both GPT
copies still match the plan, and they read the GPT back after each write
(backup copy first, so the primary that the bootloader reads stays intact
if anything stops).

Options of `esp_linux.py`: `--esp-mib` (512), `--esp-name` (`esp`),
`--root-name` (`linux`), `--root-label` (`myron-root`, the label the myron
initramfs requires).

`prebuilt/f2fs-shrink-aarch64` is a static aarch64 build of
`f2fs-shrink.c`:

```sh
aarch64-linux-gnu-gcc -static -O2 -o f2fs-shrink-aarch64 f2fs-shrink.c
```

Tests: `python3 -m unittest test_dual_sys test_esp_linux`.

**Keep every bundle folder**: it holds the original GPT copies.
