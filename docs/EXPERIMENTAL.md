# Experimental: flash LED and DisplayPort audio

Both are written and build, but were **never tried on the phone**. Test them
when you can, with the way back ready.

## Flash LED (torch)

The kernel (`myron/all`) enables the PMH0101 flash LED driver with the stock
currents: `led-0` yellow on source 1 (500 mA), `led-1` white on sources 2+3
(500 mA torch, 2 A flash, 1.28 s flash timeout).

```sh
ls /sys/class/leds/ | grep flash          # expect yellow:flash-0 and white:flash-1
cat /sys/class/leds/white:flash-1/max_brightness
echo 1 | sudo tee /sys/class/leds/white:flash-1/brightness     # lowest torch level
echo 0 | sudo tee /sys/class/leds/white:flash-1/brightness     # off
```

Start with brightness 1 and keep it short: the LED gets hot. Report what
`dmesg | grep -i flash` says. There is no torch toggle in GNOME yet; a small
shell script or a GNOME extension can write that file.

## DisplayPort audio

Three parts, all needed:

1. **Kernel DT**: branch `myron/dp-audio` (= `myron/all` + one DT commit that
   links the DSP's `DISPLAY_PORT_RX_0` to the DP controller's audio codec, as
   on the Nubia NX809J). Only the DTB changes: build it and copy
   `kaanapali-xiaomi-myron.dtb` to `ESP:/Boot/` (keep the old one as
   `kaanapali-xiaomi-myron.dtb.pre-dpaudio`).
2. **Topology**: `myron-setup --only audio --dp-audio` installs
   `Xiaomi-Myron-dp-tplg.bin` as the active
   `/lib/firmware/qcom/kaanapali/Xiaomi-Myron-tplg.bin` (MultiMedia6 ->
   DISPLAY_PORT_RX_0, built from `myron-setup/data/topology/Xiaomi-Myron-tdm-dp.m4`).
3. **UCM**: already in place; it adds the "HDMI" (USB-C display) device and the
   DP route only when the topology has the DP mixer, so the speaker-only setup
   is not affected.

Reboot, plug in the monitor, choose it in GNOME's sound output.

**Way back** if the speakers stop working too:

```sh
sudo cp /lib/firmware/qcom/kaanapali/Xiaomi-Myron-speakers-tplg.bin \
        /lib/firmware/qcom/kaanapali/Xiaomi-Myron-tplg.bin     # (or under updates/)
sudo reboot
```

and put the old DTB back on the ESP. A broken topology silences all audio, which
is why this is opt-in.

Rebuild the topology: `m4 -I myron-setup/data/topology/lib -I <linux-msm/audioreach-topology>
Xiaomi-Myron-tdm-dp.m4 > x.conf && alsatplg -c x.conf -o Xiaomi-Myron-dp-tplg.bin`
(the speaker-only `Xiaomi-Myron-tdm.m4` rebuilds the shipped topology byte for byte).
