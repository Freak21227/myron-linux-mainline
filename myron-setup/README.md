# myron-setup

Makes the hardware of the Xiaomi POCO F8 Ultra (myron, SM8850) work on a
freshly installed **systemd** distribution that boots the myron kernel:

| Component      | What it sets up |
|----------------|-----------------|
| `firmware`     | ADSP, modem, IPA (and SoCCP if present) firmware, joined from the split `.mdt/.bNN` images; Adreno 840 zap shader and microcode |
| `modem`        | `rmtfs` and `tqftpserv` built from pinned sources, copies of the modem EFS partitions, modem crash-recovery rule |
| `modemmanager` | ModemManager 1.24.2 with upstream fix 9317cbc4 (it crashed when a call started) |
| `sensors`      | hexagonrpcd with registry writes + odm configs, sensor configs and registry, iio-sensor-proxy with Qualcomm SSC support |
| `audio`        | speaker/microphone AudioReach topology, TFA9865 amplifier tuning, ALSA UCM (HiFi + Voice Call) |
| `voice`        | call audio: voice profile generated from the stock ACDB, `adsprpcd audiopd`, a watcher that starts the DSP voice session during calls |
| `haptics`      | vibrator for feedbackd (udev rule + `xiaomi,myron` theme) |
| `wifi`         | WCN7860 firmware, the stock MAC address, regulatory database |
| `bluetooth`    | WCN7860 Bluetooth firmware, public address (Wi-Fi MAC + 1) |
| `usb`          | USB gadget (serial + ethernet, 172.16.42.1) when a PC is attached |
| `gpu`          | Mesa built from a known-good commit, only if the distribution's Mesa does not drive the Adreno 840 |
| `video`        | Iris video decoder/encoder firmware (H.264, HEVC, VP9, AV1) from the firmware partition; GStreamer and FFmpeg V4L2 codecs |
| `suspend`      | s2idle as the sleep mode (systemd `MemorySleepMode`, for boot loaders without `mem_sleep_default=s2idle`), `myron-suspend-test` in `/usr/local/sbin` |

## Use

Copy this directory to the phone and run, as root:

```sh
./myron-setup            # everything (asks before starting)
./myron-setup check      # after the reboot: what is set up and what works
./myron-setup list       # components
./myron-setup deps       # distribution packages it installs
./myron-setup --only audio,voice --yes
```

Options: `--slot a|b` (Android slot to read, default: the active one),
`--regdom TR` (Wi-Fi country), `--mesa auto|build|skip`, `--no-packages`,
`--skip a,b`. Reboot when it is done.

Running it again is safe: unchanged files are left alone, sources are only
rebuilt when their pinned revision changes, and the modem's EFS copies in
`/var/lib/rmtfs` are never replaced (the modem writes to them).

## Requirements

- the myron kernel and the ESP boot chain (the ESP initramfs already holds
  the ADSP and GPU firmware, which load before the root file system)
- Android still installed: all firmware and calibration comes from the
  phone's own partitions (`modem_X`, `bluetooth_X`, `soccp_X`, `dsp_X`, `persist`,
  `modemst1/2`, `fsc`, `fsg`, and `vendor_X`/`odm_X` inside `super`)
- internet access (sources are fetched at pinned commits; the fastrpc
  tarball is checked against its SHA-256)
- about 6 GB free in `/var/cache`; Python 3.11+
- package manager: apt (Debian, Ubuntu, Mobian), dnf (Fedora) or pacman
  (Arch Linux ARM). Elsewhere install the packages from `deps` and use
  `--no-packages`.

## Safety

- Android's partitions are only **read**: FAT ones are mounted `ro`, ext4
  ones `ro,noload` (no journal replay), logical partitions are copied out of
  `super` by `lib/androidparts.py`, which opens it `O_RDONLY` and checks the
  slot's metadata. Partitions are found by name, and the file system type
  is checked before mounting.
- Nothing outside the root file system is written. Package-owned files are
  not overwritten: firmware that linux-firmware may also ship goes to
  `/lib/firmware/updates`, our units live in `/etc/systemd/system`, programs
  and private libraries built here go to `/usr/local`.
- Distribution units that would harm or conflict are masked: `rmtfs` (its
  default `-P` serves Android's own EFS partitions to the modem),
  `tqftpserv-populate-readwrite` (mounts persist writable), `pd-mapper` and
  `qrtr-ns` (the kernel provides both), the generic `hexagonrpcd-*` units
  and `q6voiced`.

Everything installed is listed in `/var/lib/myron-setup/files`; the log is
`/var/log/myron-setup.log`.

## Files

```
myron-setup               the script
lib/androidparts.py       read-only GPT slot / super (LP) / .mdt helpers
files/                    units, udev rules, helpers, UCM, topology, theme
files/sbin/myron-suspend-test   s2idle self-test (see below)
patches/                  hexagonrpcd, ModemManager and voicegen patches
data/voice.toml           voice profile description (+ MVSA v2 -> v1)
```

## Tested

On a PC, against the stock images and the files running on the phone:
the joined ADSP/modem/IPA images and the installed firmware tree are
byte-identical to the ones in use; the voice profile generated from the
stock ACDB is identical to the one used for calls (md5 802dcfaf); super/GPT
parsing on synthetic images; EROFS extraction of the stock vendor image;
all pinned sources fetch, the patches apply, and rmtfs, tqftpserv and
hexagonrpcd build and resolve their private libraries; package names exist
in Debian trixie, Fedora 43 and Arch. A complete run on the phone itself
has not been done yet.

## Suspend test

Suspend (s2idle) is in the kernel since `myron/all` 679f77a but has not
been tried on the phone. Once, after `myron-setup` and a reboot:

```sh
sudo myron-suspend-test        # ~4 minutes, do not touch the phone
```

It runs the kernel's `pm_test` freezer/devices steps and two real 30 s
sleeps woken by the RTC, and records Wi-Fi, Bluetooth, modem, sensors,
`suspend_stats` and the RPMh sleep counters before and after each step.
Read `/var/log/myron-suspend/<time>/summary.txt` (also on the ESP under
`logs/`). If the phone hangs, force a reboot (Power + Volume Down, ~10 s)
and run it again: it saves the crashed boot's kernel log and pstore first.
Wake-on-WLAN is not configured; Wi-Fi reconnects after waking.
