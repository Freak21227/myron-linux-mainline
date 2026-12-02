# USB mass storage from TWRP

Shows the phone's `esp` and/or `linux` partition to a PC as a USB disk, so
the PC can copy boot files, write a root file system image or run `fsck`.
Based on the Project-Silicium TWRP mass storage method
(https://github.com/Project-Silicium/Guides, `SoCs/Snapdragon/Mass-Storage`),
which exports the whole LUN 0 (`/dev/block/sda`); this one exports only the
named partitions.

```sh
./mass-storage.sh start            # esp + linux, read-write
./mass-storage.sh start linux      # only the root partition
./mass-storage.sh start esp --ro   # read-only
./mass-storage.sh status
./mass-storage.sh stop             # eject on the PC first!
```

`mass-storage.sh` runs on the PC: it pushes `twrp-mass-storage.sh` to the
phone's `/tmp` and runs it. With adb on Windows/WSL use `ADB=adb.exe`. Without
the wrapper:

```sh
adb push twrp-mass-storage.sh /tmp/
adb shell sh /tmp/twrp-mass-storage.sh start
```

How it works: in TWRP's configfs gadget (`g1`) it adds a `mass_storage.0`
function with one LUN per partition, sets the IAD class codes Windows needs
for a composite device, and rebinds the USB controller (found in
`/sys/class/udc`, `a600000.usb`-style). adb stays in the same gadget and
reconnects after a few seconds. `stop` removes the function and restores the
class codes.

Safety:
- partitions are found by **GPT name** (`/dev/block/by-name/esp|linux`) only;
  nothing else can be exported
- it refuses a partition that is mounted in TWRP (unmount it in TWRP's
  Mount menu first)
- writes are on by default. Eject the disk on the PC before `stop` or a
  reboot, or the file system will be left dirty.

Windows cannot read ext4: use a Linux PC (WSL2 can attach it with
`wsl --mount`) for the `linux` partition.
