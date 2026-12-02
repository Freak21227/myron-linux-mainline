# Installing Linux on the POCO F8 Ultra (myron)

This guide turns a stock POCO F8 Ultra into an Android + Linux dual boot
phone. Android keeps working; Linux gets its own partitions carved out of
`userdata`.

```
power on ──> ABL ──> boot_b (stock Android kernel, patched)
                         │
                         ├── no key ─────────────> Android
                         └── Volume Up held ─────> UEFI (SM8850_EFI.fd)
                                                     └─> GRUB on "esp"
                                                           └─> vmlinuz.efi + DTB + initramfs
                                                                 └─> root fs on "linux" (label myron-root)
```

Time: about two hours the first time. You need a Linux PC (WSL works for
everything except mounting ext4 over USB), a USB-C cable and `adb`/`fastboot`.

---

## 0. Read this first

First read the warnings at the top of the [README](../README.md): you do all of
this at your own risk, the project was written with AI assistance, and the steps
below can erase data or brick the phone if done wrong.

- **The UFS holds everything**, including partitions that cannot be
  rebuilt (`persist`, `modemst1/2`, `fsg`, `fsc`, calibration). A write to
  the wrong partition can make the phone lose its IMEI or Wi-Fi/BT
  calibration for good. Every tool here finds partitions **by GPT name**,
  never by number; do the same when you type commands yourself.
- **Back up** before you change the partition table: the GPT of every LUN,
  `persist`, `modemst1`, `modemst2`, `fsg`, `fsc`, both `boot_X`, `vbmeta_X`.
- An Android OTA rewrites `boot` and removes the dual boot (see
  [section 10](#10-after-an-android-update)). Linux is not touched.
- Nothing here is supported by Xiaomi. You do it at your own risk.

## 1. Unlock and install TWRP

1. Unlock the bootloader the official Xiaomi way (Mi Unlock / HyperOS
   community unlock). This wipes the phone.
2. Flash a custom recovery for myron to `recovery_a` and `recovery_b`. The
   reference phone uses **YARP**:
   https://xdaforums.com/t/yarp-recovery.4805203/ (TWRP or OrangeFox work too).
   It must give a **root adb shell** in recovery. This guide says "TWRP" for
   whichever recovery you use; menu names (e.g. Wipe > Format Data) may differ
   slightly in YARP.
3. Boot TWRP: phone off, hold **Power + Volume Up** from the start, or
   `adb reboot recovery`.

Back up now, from TWRP (`/sdcard` is lost if you format data later, so pull
it to the PC):

```sh
for p in persist modemst1 modemst2 fsg fsc boot_a boot_b vbmeta_a vbmeta_b; do
	adb shell "dd if=/dev/block/by-name/$p of=/tmp/$p.img bs=1M" && adb pull /tmp/$p.img
	adb shell rm /tmp/$p.img
done
```

## 2. Make room: shrink userdata, create `esp` + `linux`

[`userdata-shrink/`](../userdata-shrink) does this in two stages, each with
a read-only `plan`, an `apply` that asks you to type a confirmation, and a
check. Run the scripts on the PC with the phone in TWRP. `/data` must be
**decrypted and mounted** in TWRP for stage 1.

**Stage 1:** shrink the userdata F2FS online and split off an empty
partition (`unixnu`):

```sh
cd userdata-shrink
python3 -I partition.py inspect
python3 -I partition.py plan  --size-gib 64 --helper prebuilt/f2fs-shrink-aarch64 --output ~/myron-split
python3 -I partition.py apply --size-gib 64 --helper prebuilt/f2fs-shrink-aarch64 --output ~/myron-split-apply
# reboot into TWRP, decrypt /data, then:
python3 -I partition.py verify --plan ~/myron-split-apply/plan.json
```

`--size-gib` is the space for Linux (ESP included). The F2FS must have that
much free space. `prebuilt/f2fs-shrink-aarch64` is built from
`f2fs-shrink.c` (static, aarch64). The bundle folder keeps the original
GPT: **keep it**.

**Stage 2:** replace `unixnu` with a 512 MiB FAT32 ESP and an ext4 root:

```sh
python3 -I esp_linux.py plan  --output ~/myron-esp
python3 -I esp_linux.py apply --output ~/myron-esp-apply
# reboot into TWRP, then:
python3 -I esp_linux.py format --plan ~/myron-esp-apply/plan.json
```

The result is `esp` (FAT32, label `ESP`) and `linux` (ext4, label
`myron-root`) on LUN 0. Boot Android once to check that it and your data
are fine.

## 3. Dual boot (Volume Up → UEFI)

[`dualboot/`](../dualboot) patches the **stock** Android kernel: a small
shellcode reads Volume Up and either continues into Android or jumps to the
UEFI firmware appended to the kernel. See [dualboot/README.md](../dualboot/README.md)
for how it works.

```sh
# active slot and its stock boot image (from TWRP)
slot=$(adb shell getprop ro.boot.slot_suffix)        # _a or _b
adb shell "dd if=/dev/block/by-name/boot$slot of=/tmp/boot.img bs=1M"
adb pull /tmp/boot.img stock-boot.img

python3 -I dualboot/tools/build-dualboot.py stock-boot.img boot-dualboot.img

adb reboot bootloader
fastboot flash boot$slot boot-dualboot.img
fastboot reboot
```

Check both ways: no key → Android. Hold **Volume Up after the logo
appears** → the UEFI menu, then GRUB (once the ESP is filled in step 5).
Undo: `fastboot flash boot$slot stock-boot.img`.

`DualBootKernelPatcher` in `dualboot/tools` is an x86_64 Linux build.

## 4. Build the kernel

```sh
git clone --recurse-submodules <this repository> myron-linux-mainline
cd myron-linux-mainline/kernel
make O=out ARCH=arm64 CROSS_COMPILE=aarch64-linux-gnu- defconfig kaanapali.config
make O=out ARCH=arm64 CROSS_COMPILE=aarch64-linux-gnu- -j$(nproc)
```

Output: `out/arch/arm64/boot/vmlinuz.efi`,
`out/arch/arm64/boot/dts/qcom/kaanapali-xiaomi-myron.dtb`, and the modules.

Faster kernel: `kernel-build/fastbuild.sh build` uses the newest kernel.org
clang with ThinLTO, `-mtune=oryon-1` and (once you have profiles) AutoFDO
and Propeller. Results are in `kernel/out-fast/dist`. The GitHub workflow in
`.github/workflows/kernel.yml` does the same build in CI.

## 5. Fill the ESP

The ESP needs GRUB, its config, the kernel, the DTB and the initramfs:

```
EFI/BOOT/BOOTAA64.EFI
EFI/BOOT/grub.cfg                 dualboot/esp/grub.cfg
Boot/vmlinuz.efi
Boot/kaanapali-xiaomi-myron.dtb
Boot/initramfs.img                step 6
Boot/version.cfg                  set myron_version="<release>" (menu text; optional)
```

A ready GRUB 2.12 (the one that boots the reference phone), its modules
and the large menu font are in [`dualboot/esp/grub/`](../dualboot/esp/grub):
copy that folder's contents to `EFI/BOOT/`. Or build GRUB yourself
(Debian/Ubuntu PC: `apt install grub-efi-arm64-bin`):

```sh
grub-mkimage -O arm64-efi -p /EFI/BOOT -o BOOTAA64.EFI \
	part_gpt fat normal configfile linux fdt search search_label \
	search_fs_file efi_gop gfxterm font echo test reboot efifwsetup
```

Optional bigger menu font: `grub-mkfont -s 40 -o dejavu-mono-bold-40.pf2
/usr/share/fonts/truetype/dejavu/DejaVuSansMono-Bold.ttf` → `EFI/BOOT/fonts/`.

To copy the files, expose the ESP over USB from TWRP
([`mass-storage/`](../mass-storage), step 7) and copy them on the PC, or
push them and mount the ESP inside TWRP:

```sh
adb shell 'mkdir -p /tmp/esp && mount -t vfat /dev/block/by-name/esp /tmp/esp'
adb shell mkdir -p /tmp/esp/EFI/BOOT /tmp/esp/Boot
adb push dualboot/esp/grub/. /tmp/esp/EFI/BOOT/      # BOOTAA64.EFI, arm64-efi/, fonts/
adb push dualboot/esp/grub.cfg /tmp/esp/EFI/BOOT/
adb push vmlinuz.efi kaanapali-xiaomi-myron.dtb initramfs.img /tmp/esp/Boot/
echo "set myron_version=\"$(cat kernel/out/include/config/kernel.release)\"" > version.cfg
adb push version.cfg /tmp/esp/Boot/
adb shell 'sync; umount /tmp/esp'
```

Do not reformat the ESP from Android/TWRP: their `newfs_msdos` cannot make
a FAT32 on the UFS 4 KiB sectors. `esp_linux.py format` (or `mkfs.fat` on a
PC) can.

## 6. Build the initramfs

[`dualboot/esp/init`](../dualboot/esp/init) is a busybox script that:
mounts the `linux` partition after checking its GPT name, ext4 magic and
label `myron-root`; brings up a USB network gadget (`172.16.42.1`, telnet
and DHCP) as a rescue shell; writes kernel logs to `ESP:/logs/`; keeps the
clock in `ESP:/time.txt` (the RTC cannot be set from Linux); then switches to
the root file system. Kernel command line switches: `myron.noswitch` (stay
in the initramfs), `myron.noroot`, `myron.rootsize=N`.

It needs the GPU and ADSP firmware (they load before `/` is mounted, see
[firmware/README.md](../firmware/README.md)). For the very first boot, take
them from Android. With root in Android (KernelSU/Magisk), or from TWRP after
mounting `vendor`, `odm` and the active `modem_X`:

```sh
mkdir -p fw/qcom/kaanapali/xiaomi/myron android-fw
adb shell su -c 'cp /vendor/firmware/gen80200_*.fw /vendor/firmware/gen80200_gmu.bin /sdcard/'
adb shell su -c 'cp $(ls /vendor/firmware/gen80200_zap.mbn /odm/firmware/gen80200_zap.mbn 2>/dev/null | head -n1) /sdcard/'
adb shell su -c 'cp /vendor/firmware_mnt/image/adsp.* /vendor/firmware_mnt/image/adsp_dtb.* /sdcard/'
adb pull /sdcard/ android-fw/       # then delete the copies on /sdcard
# if a path is different on your build: adb shell su -c 'find / -name adsp.mdt 2>/dev/null'

cp android-fw/gen80200_{sqe.fw,gmu.bin,aqe.fw} fw/qcom/
cp android-fw/gen80200_zap.mbn fw/qcom/kaanapali/xiaomi/myron/
python3 -I myron-setup/lib/androidparts.py squash android-fw/adsp.mdt     fw/qcom/kaanapali/xiaomi/myron/adsp.mbn
python3 -I myron-setup/lib/androidparts.py squash android-fw/adsp_dtb.mdt fw/qcom/kaanapali/xiaomi/myron/adsp_dtb.mbn
```

A static aarch64 busybox: from Debian's `busybox-static` arm64 package
(`apt download busybox-static:arm64`, then `dpkg-deb -x` it and use
`bin/busybox`). Then:

```sh
python3 -I dualboot/esp/mkinitramfs.py --busybox busybox --firmware fw -o initramfs.img
```

Optional boot splash: run `dualboot/esp/plymouth-overlay.sh /tmp/ply` on the
phone's Linux (with plymouth installed), add `--overlay /tmp/ply`, and keep
`splash` on the command line (the default GRUB entry has it).

## 7. Install a root file system

Any systemd distribution for arm64 works; the reference setup is Debian
(testing) with GNOME Shell Mobile. The init only switches to the root if
it finds **`/etc/myron-switch`**; without it the phone stays in the
initramfs (setup mode, telnet `172.16.42.1`).

Expose the `linux` partition to a Linux PC from TWRP:

```sh
mass-storage/mass-storage.sh start linux       # or: both (esp + linux)
```

A new disk appears on the PC (ext4, label `myron-root`). Then, as root on
the PC (needs `debootstrap` and `qemu-user-static`):

```sh
mount /dev/disk/by-label/myron-root /mnt
debootstrap --arch=arm64 trixie /mnt http://deb.debian.org/debian
cat > /mnt/etc/fstab <<'EOF'
LABEL=myron-root  /          ext4  defaults,noatime,x-systemd.growfs  0 1
LABEL=ESP         /boot/efi  vfat  defaults,noauto,nofail             0 2
EOF
touch /mnt/etc/myron-switch
echo myron > /mnt/etc/hostname
chroot /mnt passwd root            # or add a user and sudo
chroot /mnt apt-get install -y openssh-server network-manager
# kernel modules: install them under usr/lib/modules (keep the /lib -> usr/lib link)
make -C kernel O=out ARCH=arm64 CROSS_COMPILE=aarch64-linux-gnu- \
	INSTALL_MOD_PATH=/mnt/usr INSTALL_MOD_STRIP=1 modules_install
umount /mnt
```

Eject the disk, then `mass-storage/mass-storage.sh stop`.

With the splash in the initramfs, stop the root fs from starting a second
`plymouthd`:

```ini
# /etc/systemd/system/plymouth-start.service.d/myron-initramfs.conf
[Unit]
ConditionPathExists=!/run/plymouth/pid
```

Instead of debootstrap you can also write a ready ext4 image with `dd` to
the exported disk; give it the label `myron-root` (`e2label`).

## 8. First boot and hardware setup

Reboot, hold **Volume Up after the logo**, pick "myron-linux <version>" in GRUB.
On a USB connection the phone is also `172.16.42.1` (DHCP gives the PC an
address), so `ssh root@172.16.42.1` works once sshd is installed.

Then run [`myron-setup`](../myron-setup) on the phone, as root, with
internet access:

```sh
./myron-setup            # all components; asks first
reboot
./myron-setup check
```

It reads the firmware and calibration from Android's partitions (read
only), builds the missing userspace (rmtfs, tqftpserv, hexagonrpcd...),
and sets up modem, calls, sensors, audio, haptics, Wi-Fi, Bluetooth, USB,
video and suspend.

**Suspend** is new and untested. Check it once with
`sudo myron-suspend-test` (see [myron-setup/README.md](../myron-setup/README.md#suspend-test))
before relying on it; the GRUB entry from `grub.cfg` already boots with
`mem_sleep_default=s2idle`.

**DisplayPort** needs no setup: a USB-C to DP/HDMI adapter or dock gives up
to 4K 60 Hz (tested). Adapters with pin assignment C get 4 DP lanes and
USB runs at 2.0 speed through them; pin D adapters get 2 lanes + USB 3. GNOME extends the desktop to it;
choose "mirror" in Settings → Displays if wanted. DP audio is not supported yet.

**Desktop:** the reference phone uses GNOME Shell Mobile with the fixes in
[`gnome-mobile/`](../gnome-mobile) (without them the lock screen never asks
for the PIN). Install the release `.deb`s or build it with `gnome-mobile/build.sh`.

**GPU for games/Vulkan apps:** [`turnip/build-turnip.sh`](../turnip) builds
Turnip with the A8XX fixes, in a separate prefix:

```sh
turnip/build-turnip.sh --deps
VK_ICD_FILENAMES=~/.local/turnip-myron/share/vulkan/icd.d/freedreno_icd.aarch64.json vkcube
```

## 9. Updating the kernel

From the PC, with the phone running Linux and reachable by ssh as root:

```sh
tools/deploy-kernel.sh pre-update 172.16.42.1
```

It installs the modules, backs up the old ESP kernel/DTB/version.cfg as
`*.pre-update` and copies the new ones; GRUB then shows the new release.
The GRUB menu has only "myron-linux <version>" and "Reboot": to go back,
restore the `*.pre-update` files (from Linux, TWRP or mass storage).

Without ssh, or when Linux does not boot: build a zip that installs from
TWRP (kernel, DTB and modules, with backups; `rollback.sh` undoes it). `CMDLINE_ADD` parameters are
added to `myron_base` in `grub.cfg` once (here: s2idle suspend, as PSCI
"deep" returns at once on this firmware):

```sh
CMDLINE_ADD="mem_sleep_default=s2idle" \
	tools/twrp-kernel-package/mkpkg.sh kernel/out-fast v7 pre-v7 "myron/all 679f77a"
adb push tools/twrp-kernel-package/out/myron-v7-kernel.zip /tmp/
# TWRP terminal: cd /tmp && mkdir k && cd k && unzip ../myron-v7-kernel.zip && sh install.sh
```

## 10. After an Android update

An OTA (or flashing a ROM in TWRP) rewrites `boot` and the dual boot is
gone; Linux and the ESP stay. Redo [step 3](#3-dual-boot-volume-up--uefi)
with the **new** stock boot image of the now active slot. Firmware
changed by the update is picked up by running `myron-setup` again (and
rebuilding the initramfs if the GPU/ADSP files changed).

## 11. Removing Linux (back to stock)

1. **Save what you want to keep** from Linux (home directory, `/var/lib/rmtfs`
   is not needed) and Android (Format Data in step 4 erases it).
2. **Dual boot off:** flash the stock boot image back to the slot you
   patched (it was saved in step 3):
   ```sh
   fastboot flash boot_$slot stock-boot.img
   ```
   After an OTA the boot image is already stock; skip this.
3. **Partitions:** in TWRP (data decrypted, `esp` and `linux` not mounted),
   from the PC:
   ```sh
   cd userdata-shrink
   python3 -I restore_userdata.py plan  --output undo-plan  --original <step 2 apply folder>
   python3 -I restore_userdata.py apply --output undo-apply --original <step 2 apply folder>
   ```
   It deletes `esp` and `linux` and grows `userdata` back over them (GPT only,
   current slot bits kept). Details: [userdata-shrink/README.md](../userdata-shrink/README.md#undo-back-to-one-userdata-stock-layout).
   Do **not** `dd` the saved `gpt-*.before` files back: they would also restore
   old A/B slot bits.
4. **Reboot into TWRP, Wipe > Format Data**, type `yes`. This recreates the
   F2FS over the whole userdata (it stays shrunk otherwise) and erases
   Android's data.
5. Reboot to Android. TWRP stays in the recovery partition; that is fine
   for an unlocked phone. **Relock the bootloader only after flashing a
   complete stock fastboot ROM** (Xiaomi's `flash_all` script, which also
   restores recovery): relocking while any partition is modified bricks the
   phone.

## Troubleshooting

| Symptom | Cause / fix |
|---|---|
| Volume Up does nothing, Android starts | Pressed too early (that is the recovery key combo) or too late; press it as soon as the logo shows. Check that `boot` of the **active** slot was flashed. |
| Phone drops to fastboot after flashing | The AVB footer was not rewritten: use `build-dualboot.py`, not the patcher alone. |
| GRUB: "ESP partition / /Boot/vmlinuz.efi not found" | ESP not labelled `ESP`, or files in the wrong folder. |
| Stuck at the splash / black screen | In GRUB press `e` on "myron-linux", replace `quiet splash loglevel=3` with `loglevel=7 earlycon=efifb`, boot with Ctrl-X. Logs are in `ESP:/logs/`. Over USB: `telnet 172.16.42.1`. |
| "is not the Linux root" in the log | The `linux` partition lacks label `myron-root` or is not ext4. |
| Stays in the initramfs | `/etc/myron-switch` is missing in the root fs. |
| No sound, modem, sensors | Run `./myron-setup check`. |
| Phone does not wake from sleep | Force a reboot (Power + Volume Down ~10 s), run `sudo myron-suspend-test` again: it saves the crashed boot's log. To avoid sleep until fixed: `systemctl mask sleep.target suspend.target`. |
| External monitor at 30 Hz | Adapter gives only 2 DP lanes (pin D) or the kernel is older than `myron/all` with DP; check `dmesg \| grep -i 'sink.*lanes'`. |
