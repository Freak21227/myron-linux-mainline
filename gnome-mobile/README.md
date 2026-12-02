# GNOME Shell Mobile for myron

The reference phone runs Debian testing with **GNOME Shell Mobile
51.1.mobile.23** (World/MobileShell) built into `/usr/local`, plus these
fixes. `myron-setup` does not install any of this (it only sets up
hardware); use it if you want the same desktop.

| Package | Upstream commit | Our change |
|---|---|---|
| mutter-mobile | `f72ccc6e` (51.1.mobile.23) | `patches/mutter-mobile-myron.diff`: no SIGABRT (`press_count > 0` assert) when a swipe gesture resets, e.g. answering a call |
| gnome-shell-mobile | `35389b1b` (51.1.mobile.23) | `patches/gnome-shell-mobile-myron.diff`, see below |
| gnome-settings-daemon-mobile | `702b09bb` (51.1.mobile.23) | none (rebuilt against our mutter) |
| callaudiod (Debian 0.1.99) | | `patches/callaudiod-active-port-fe87a92.patch` (upstream fe87a92): no crash in the GDM greeter / at logout |

`gnome-shell-mobile-myron.diff`:

- `screenShield.js`: the session never locked (`Meta.PowerSaveMode` is not
  introspectable; `cancel()` was renamed `cancelUnlock()` in the mobile fork).
  Without this, waking the phone goes straight to the desktop with no PIN.
- `shellDBus.js`: power button. gsd-media-keys sends `SetActive(true)` on
  every press, also the one that wakes the screen; now the waking press is
  ignored, a press on the desktop blanks and locks at once (1.64 s → 0.43 s).
- `authPrompt.js`: PIN entry could get stuck ("No pending request").
- `keyboard.js`: the on-screen keyboard left windows unmaximized/cut off
  (mutter 51 dropped the direction argument), a crash when a window closed
  with the keyboard up, and haptic feedback on key presses (feedbackd).
- `_app-grid.scss`: the app grid used 4 px spacing and clustered in the middle.

## Install

The release has `.deb`s of exactly the tested install (`mkdebs.sh` output,
version `51.1.mobile.23+myron3`; `myron-mesa` is Mesa 8a9009e with the
Adreno 840 working):

```sh
sudo apt install ./myron-*.deb          # Debian testing, arm64
sudo systemctl restart gdm              # or reboot
sudo apt remove 'myron-*'               # back to Debian's GNOME
```

After installing, empty the app-grid layout once so it does not keep holes
for apps that are not installed:
`gsettings set org.gnome.shell app-picker-layout-mobile "@aa{sv} []"` (as the user).

## Build it yourself

```sh
sudo apt build-dep mutter gnome-shell gnome-settings-daemon
sudo ./build.sh                # clones at the commits above, applies the patches
sudo SRC=/root/src ./mkdebs.sh # optional: package the install as .debs
```

The callaudiod fix: `apt source callaudiod`, apply the patch,
`dpkg-buildpackage -b`.

GNOME components are GPL-2.0-or-later; the patches are under the same license.
