# Prebuilt GRUB for the ESP

Copy this folder's contents to `ESP:/EFI/BOOT/` (next to `../grub.cfg`):

```
EFI/BOOT/BOOTAA64.EFI                     GRUB 2.12, arm64-efi standalone image
EFI/BOOT/arm64-efi/                       GRUB 2.12 modules (for insmod)
EFI/BOOT/fonts/dejavu-mono-bold-40.pf2    large menu font (grub.cfg uses gfxterm with it)
EFI/BOOT/grub.cfg                         ../grub.cfg
```

| File | md5 | Notes |
|---|---|---|
| `BOOTAA64.EFI` | 32b5322189b907baa232fafd79f78dc3 | the binary booting the phone since 2026-11-15; prefix `/EFI/BOOT`, modules in a memdisk |
| `fonts/dejavu-mono-bold-40.pf2` | e8d81d1839d1dde7f262a29b30999caa | `grub-mkfont` 2.12 from DejaVu Sans Mono Bold, 40 px (the phone's copy was made with grub-mkfont 2.14; the PF2 format is the same) |

Rebuild instead of using the binary (Debian/Ubuntu: `apt install grub-efi-arm64-bin grub-common fonts-dejavu-core`):
use the `grub-mkimage` command in [docs/GUIDE.md](../../../docs/GUIDE.md#5-fill-the-esp), then

```sh
cp -r /usr/lib/grub/arm64-efi .
grub-mkfont -s 40 -o fonts/dejavu-mono-bold-40.pf2 \
	/usr/share/fonts/truetype/dejavu/DejaVuSansMono-Bold.ttf
```

License: GNU GRUB is GPL-3.0-or-later. Source: https://ftp.gnu.org/gnu/grub/grub-2.12.tar.xz
(GRUB 2.12 from a distribution's grub-efi-arm64 package; which distribution's build was not recorded). DejaVu fonts: Bitstream Vera / DejaVu license.
