# Firmware

This repository does **not** contain the firmware blobs. They are signed
Qualcomm/Xiaomi images that may not be redistributed, and they also exist on
every POCO F8 Ultra already. Take them from the phone's own Android
partitions.

## Where each file comes from

| File(s) under `/lib/firmware/` | Used by | Comes from |
|---|---|---|
| `qcom/gen80200_sqe.fw`, `qcom/gen80200_gmu.bin`, `qcom/gen80200_aqe.fw` | Adreno 840 GPU | `vendor_X` (`firmware/`), inside `super` |
| `qcom/kaanapali/xiaomi/myron/gen80200_zap.mbn` | GPU (secure mode) | `odm_X`, inside `super` |
| `qcom/kaanapali/xiaomi/myron/adsp.mbn`, `adsp_dtb.mbn` | ADSP: audio, sensors, USB-C/battery (pmic_glink) | `modem_X` (joined from `.mdt` + `.bNN`) |
| `qcom/kaanapali/xiaomi/myron/modem.mbn`, `modem_dtb.mbn`, `modem_pr/`, `modem_oem/` | modem | `modem_X` (`image/`) |
| `qcom/kaanapali/xiaomi/myron/ipa_fws.mbn` | IPA (mobile data) | `modem_X` |
| `qcom/kaanapali/xiaomi/myron/soccp.mbn`, `soccp_dtb.mbn` | SoCCP (only needed to restart it) | `soccp_X` (`image/`, ready `.mbn`) |
| `qcom/kaanapali/xiaomi/myron/vpu40_2v.mbn` | Iris video codec | `modem_X` / `odm_X` |
| `qcom/kaanapali/xiaomi/myron/tfa98xx.cnt` | speaker amplifiers (TFA9865) | `odm_X` |
| `qcom/kaanapali/xiaomi/myron/*.jsn` | remoteproc service lists | `dsp_X` / `modem_X` |
| `updates/ath12k/WCN7860/hw2.0/` (amss, m3, aux_ucode, board, regdb, qdss.cfg) | Wi-Fi (WCN7860) | `modem_X` (`image/peach/`) |
| `updates/qca/brhbtfw20.tlv`, `brhbtnv20.b3e` | Bluetooth (WCN7860) | `bluetooth_X` |

`X` is the active Android slot (`a` or `b`).

## How to get them

On the phone, booted into Linux, as root:

```sh
cd myron-setup
./myron-setup --only firmware,wifi,bluetooth,video
```

It reads the Android partitions **read-only** (found by name, active slot),
joins the split images and installs them. See [`../myron-setup/README.md`](../myron-setup/README.md).

### Firmware needed before the root file system

The GPU and ADSP firmware must be in the **initramfs**: the display and
USB-C come up before `/` is mounted. After the step above, copy them into a
folder and rebuild the initramfs:

```sh
# myron-setup puts a file under /lib/firmware/updates/ when the
# distribution already ships one with the same name: prefer that copy
for f in qcom/gen80200_sqe.fw qcom/gen80200_gmu.bin qcom/gen80200_aqe.fw \
         qcom/kaanapali/xiaomi/myron/gen80200_zap.mbn \
         qcom/kaanapali/xiaomi/myron/adsp.mbn qcom/kaanapali/xiaomi/myron/adsp_dtb.mbn; do
	src=/lib/firmware/updates/$f; [ -e "$src" ] || src=/lib/firmware/$f
	install -D -m644 "$src" "fw/$f"
done
python3 -I ../dualboot/esp/mkinitramfs.py --busybox /bin/busybox --firmware fw -o initramfs.img
```

`/bin/busybox` must be a **static** build (Debian: `apt install busybox-static`).

The very first boot needs an initramfs with these files before myron-setup
has run. [`../docs/GUIDE.md`](../docs/GUIDE.md#6-build-the-initramfs) shows how
to pull them from Android with root and prepare them on the PC
(`myron-setup/lib/androidparts.py squash` joins `.mdt` + `.bNN` into one `.mbn`).

`MANIFEST.sha256` lists the hashes of the files on the reference phone, so
you can check what you extracted. Different hashes after an Android update
are expected.
