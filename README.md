# myron Linux mainline

> [!CAUTION]
> **Read this before you touch your phone.** This is an experimental hobby port, not a
> finished product. You use it **entirely at your own risk**; the authors take **no
> responsibility** for bricked phones, lost data, lost IMEI/network, damaged hardware,
> voided warranty or anything else that happens.

> [!WARNING]
> **Data loss and bricking.**
> - Installing needs an unlocked bootloader (unlocking **wipes the phone**) and
>   **repartitions the internal UFS**: userdata is shrunk and two partitions are added.
>   The UFS also holds Android's critical partitions (`persist`, `modemst1/2`, `fsg`,
>   `fsc`, boot chain). Writing to the wrong one can lose the IMEI, Wi-Fi/Bluetooth
>   calibration, or make the phone unbootable.
> - **Back up everything first**, including those partitions (guide step 1), and keep
>   the backups off the phone. Undoing the install needs "Format Data", which erases
>   Android's data.
> - An Android OTA removes the dual boot; a careless restore of old partition tables
>   can break A/B booting.

> [!WARNING]
> **AI-assisted work.** Large parts of this project (kernel patches, scripts, tools and
> documentation) were written with the help of an AI coding assistant (Claude, Anthropic)
> and reviewed and tested by a human on **one** phone. It can contain mistakes that
> nobody has noticed yet. Read scripts before you run them, especially anything that
> writes to partitions.

> [!IMPORTANT]
> - **Do not rely on it for emergency calls.** Calls work, but the modem stack is not
>   certified; a modem crash needs a reboot.
> - **Charging and thermal management are not stock.** Charging is slow and uses
>   different limits; do not leave the phone charging unattended in hot places.
> - **Tested on one device only:** POCO F8 Ultra (myron), HyperOS firmware OS4.0.1.0
>   (EEA). Other firmware versions or regions may behave differently.
> - Suspend and several tools are **untested** (see Status below).
> - Banking apps and other integrity checks in Android may stop working once the
>   bootloader is unlocked.
> - Not affiliated with Xiaomi, Qualcomm or any other company. No firmware is
>   distributed here: it is read from your own phone.

Mainline Linux on the Xiaomi POCO F8 Ultra (myron, Snapdragon SM8850 "Kaanapali").
Android stays installed: press Volume Up after the boot logo to go UEFI -> GRUB -> Linux.

## Status

Kernel: Linux 7.4-rc4 + the myron patches (branch `myron/all`). Reference
setup: Debian testing + GNOME Shell Mobile. Details and history:
[docs/STATUS.md](docs/STATUS.md).

### Works (tested on the phone)

| Area | Notes |
|---|---|
| Display | 120 Hz panel, backlight, early boot splash (Plymouth in the initramfs) |
| Touchscreen | FocalTech FT3683, multi-touch, survives screen off/on |
| GPU | Adreno 840: OpenGL ES/GL (freedreno), Vulkan (Turnip with the patches in `turnip/`) |
| Wi-Fi | WCN7860 (ath12k), stock MAC address |
| Bluetooth | WCN7860, A2DP audio (stock b3e NVM for normal range) |
| Modem | mobile data, voice calls with audio (earpiece and speaker) via ModemManager (SMS not tested) |
| Audio | both stereo speakers, all 3 microphones, call audio |
| Haptics | vibrator for feedbackd, keyboard feedback |
| USB-C | dual role: host with VBUS out (USB audio DAC tested) and gadget (serial + network to a PC) |
| Battery | level, voltage, current, temperature (bq27z561), charging |
| Video | Iris hardware decode (H.264, HEVC, VP9, AV1) and encode (H.264, HEVC) via V4L2 |
| DisplayPort | over USB-C, up to 4K 60 Hz (extended desktop) |
| Sensors | accelerometer: auto-rotate |
| Boot | Android untouched, Volume Up after the logo -> UEFI -> GRUB -> Linux |

### Partly working

| Area | Problem |
|---|---|
| Sensors | light sensor values are imprecise; proximity gives no data (so the screen does not turn off at the ear during calls) |
| Charging | slow, about 7.5 W: no fast charging (stock uses Xiaomi PPS + the SC8581 charge pump, not ported) |
| DisplayPort | adapters with pin assignment C use all 4 lanes, then USB runs at 2.0 speed |

### Ready but not tested yet

- Suspend (s2idle) with Wi-Fi, Bluetooth, modem and sensor wake-up: test it
  once with `sudo myron-suspend-test` before relying on it.
- Flash LED (rear camera flash/torch): enabled in the kernel with the stock
  currents (`/sys/class/leds/*:flash-*`), never switched on yet. See
  [docs/EXPERIMENTAL.md](docs/EXPERIMENTAL.md).
- DisplayPort audio: kernel link on branch `myron/dp-audio`, topology and UCM
  ready, opt-in with `myron-setup --dp-audio`. See
  [docs/EXPERIMENTAL.md](docs/EXPERIMENTAL.md).
- USB 3 data speed.
- A complete `myron-setup` run on a fresh install (every part was checked
  separately).

### Not working / not done

- Back speaker (third amplifier)
- Cameras
- Fingerprint reader, NFC (not investigated)
- Modem crash recovery: a modem restart freezes the phone, so recovery is
  disabled; if the modem crashes, reboot

### Known issues

- The touchscreen can rarely stop responding after waking the phone; the
  driver re-initializes it when the controller restarts, but the case was
  never caught in the act.
- If `iio-sensor-proxy` is restarted during a session, the auto-rotate
  toggle disappears until you log out and in again.
- GNOME Shell Mobile needs the fixes in `gnome-mobile/`: without them the
  lock screen never asks for the PIN, the power button is slow, and
  answering a call by swiping can crash the shell.
- Some apps do not open full screen in GNOME Shell Mobile.
- "deep" suspend is not supported by the firmware; only s2idle
  (`mem_sleep_default=s2idle`, set in `grub.cfg`).
- An Android OTA rewrites the boot image and removes the dual boot; redo
  step 3 of the guide (Linux and the ESP stay).
- The distribution's Mesa may not know the Adreno 840 yet; `myron-setup`
  builds a known-good Mesa when needed.
- The kernel is a release candidate (7.4-rc4).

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
