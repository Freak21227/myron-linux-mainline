# Project status and handover (2026-12-02)

Kernel: `kernel/` = branch `myron/all` at 679f77a (Linux 7.4-rc4 + 211
myron commits). Everything that was made to work is in that one branch.
The same patches are exported as a plain series in `myron-patches/all/`
(outside this repo) and as git bundles (`myron-all.bundle` +
`myron-all-dp.bundle`).

## Works (tested on the phone)

Display 120 Hz, touch, GPU (freedreno/Turnip), Wi-Fi, Bluetooth (A2DP),
modem with mobile data and calls (speaker and earpiece), speakers, all 3
microphones, haptics, USB-C dual role (host + gadget), battery/charging,
Iris video decode (H.264, HEVC, VP9, AV1) and encode, DisplayPort 4K 60 Hz,
sensors (accelerometer/rotation).

## Ready but never run on the phone

| What | Where | How to check |
|---|---|---|
| s2idle suspend, Wi-Fi/BT/modem/sensor wake (CESTA, SMP2P sleep state, PCIe power-off) | kernel 679f77a, `myron-setup` component `suspend` | `sudo myron-suspend-test` |
| `myron-setup` as a whole on a fresh install | `myron-setup/` | `./myron-setup` then `./myron-setup check` (each part was verified on a PC and on the hand-set-up phone) |
| TWRP mass storage, new initramfs init, Plymouth overlay, Turnip builder | `mass-storage/`, `dualboot/`, `turnip/` | see their READMEs |
| fast clang build booted once; AutoFDO/Propeller profiles never collected | `kernel-build/` | needs BRBE/SPE on the phone |
| CPU passive trip points 110 °C | kernel | watch `/sys/class/thermal` under load |

## Not done

- DP audio: needs `#sound-dai-cells` on `mdss_dp0`, a DISPLAY_PORT_RX
  graph in the AudioReach topology and UCM. A broken topology silences all
  audio, so try it only with a way back (keep the old `.tplg`).
- Back speaker (amplifier 0x34, TDM slot 2): needs 3 channels in the topology.
- Sensors: light sensor imprecise (needs the BACKLIGHT oem-config notify),
  proximity gives no data.
- Modem crash recovery: a modem restart freezes the SoC (IPA micro-controller
  still running); recovery is disabled. Same on the nx809j port.
- Cameras, flash LED.
- Touch: firmware self-restart recovery is in, but the intermittent bug was
  never caught in the act (`dmesg | grep 'firmware restarted'`).

## Publishing

Nothing is pushed yet. To publish under your own GitHub account:

1. Push the kernel branch to your fork of Linux:
   `cd ~/linux && git remote add mine https://github.com/<you>/linux && git push mine myron/all`
   (`~/linux` is a shallow clone: if the push is refused for missing history,
   `git fetch --unshallow origin` first, or push from `myron-all.bundle`).
2. Point the submodule at it: in `.gitmodules` set
   `url = https://github.com/<you>/linux`, then `git submodule sync` and commit.
3. Create the repository on GitHub and push this one:
   `git remote add origin https://github.com/<you>/myron-linux-mainline && git push -u origin main`
4. Release (optional, as a draft):
   `tools/release/publish-release.sh tools/release/out/<release> <you>/myron-linux-mainline <tag>`
   The release files contain binaries under the GPL: publish them only after
   step 1, so the kernel source they were built from is public.

No firmware blobs are in any repo or release file (only
`firmware/MANIFEST.sha256`); keep it that way, they are not redistributable.
