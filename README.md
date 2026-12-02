# myron Linux mainline

Mainline Linux on the Xiaomi POCO F8 Ultra (myron, Snapdragon SM8850 "Kaanapali").
Android stays installed: press Volume Up after the boot logo to go UEFI -> GRUB -> Linux.

## Status

| Works | Partly | Not yet / untested |
|---|---|---|
| Display (120 Hz), touch, GPU (Turnip), Wi-Fi, Bluetooth, modem + mobile data + calls, speakers, 3 mics, haptics, USB-C dual role, battery, Iris video decode/encode, DisplayPort over USB-C (4K 60 Hz) | sensors (rotation OK, light imprecise, proximity dead) | suspend (kernel + setup ready, untested: run `myron-suspend-test`), DP audio, back speaker, cameras, flash LED, USB 3 data, modem crash recovery |

## Contents

| Path | What |
|---|---|
| `kernel/` | Linux 7.4-rc4 + myron patches (submodule, branch `myron/all`) |
| `docs/GUIDE.md` | the full installation guide |
| `docs/STATUS.md` | what works, what is untested, what is left, how to publish |
| `kernel-build/` | optimized clang build (ThinLTO, AutoFDO, Propeller) |
| `tools/deploy-kernel.sh` | install a built kernel on the running phone over ssh |
| `tools/twrp-kernel-package/` | build a zip that installs a kernel from TWRP (with backups and rollback) |
| `tools/myron-suspend-test` | on the phone: s2idle self-test, logs to /var/log/myron-suspend and the ESP (installed by `myron-setup`) |
| `userdata-shrink/` | shrink Android userdata (F2FS) and create the `esp` + `linux` partitions from TWRP |
| `dualboot/` | boot_b patcher (Volume Up -> UEFI), UEFI FD, GRUB config, initramfs |
| `mass-storage/` | expose `esp`/`linux` to the PC as USB disks from TWRP |
| `firmware/` | which firmware is needed and where it comes from (no blobs) |
| `myron-setup/` | one script that sets up all hardware on a fresh systemd distro |
| `turnip/` | Mesa Turnip patches for the Adreno 840 + build script |
| `gnome-mobile/` | GNOME Shell Mobile fixes (lock screen, power button, PIN, keyboard, swipe crash), build + .deb scripts |

## Install, in short

Full step-by-step guide: **[docs/GUIDE.md](docs/GUIDE.md)**.

1. Unlock the bootloader, flash TWRP, back up everything.
2. `userdata-shrink/`: `partition.py plan/apply/verify`, then `esp_linux.py plan/apply/format`.
3. `dualboot/tools/build-dualboot.py stock-boot.img out.img`, flash it to the active boot slot.
4. Copy GRUB, kernel, DTB and initramfs to the ESP. Write a root file system to `linux`
   (label `myron-root`), e.g. through `mass-storage/mass-storage.sh start`.
5. Boot Linux and run `myron-setup` as root.

Read the warnings first: the UFS holds Android's critical partitions. Always resolve
partitions by name and keep backups.

## License

GPL-2.0 (see [LICENSE](LICENSE)), unless a file or folder says otherwise:

| Part | License |
|---|---|
| `kernel/` | the Linux kernel's own (GPL-2.0, see `kernel/COPYING`) |
| `userdata-shrink/` | BSD-2-Clause-Patent (from UniXNU dual_sys) |
| `dualboot/tools/DualBootKernelPatcher`, `DualBootPatchRemover`, `dualboot/uefi/SM8850_EFI.fd` | Project-Aloha's (mu_aloha_platforms; the UEFI image is built from it) |
| `dualboot/esp/grub/` | GNU GRUB 2.12, GPL-3.0-or-later |
| `gnome-mobile/patches/` | GPL-2.0-or-later (GNOME), callaudiod GPL-3.0-or-later |
| `turnip/patches/` | MIT (Mesa) |

No firmware blobs are included.

## Credits

Project-Aloha (DualBootKernelPatcher, mu_aloha_platforms UEFI), Project-Silicium
(mass storage method), UniXNU dual_sys (userdata split), DroidDeck (Turnip A8XX work),
the nx809j-mainline (RedMagic 11 Pro) port.
