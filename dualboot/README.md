# Dual boot: Android + UEFI/Linux

| Want | Do |
|---|---|
| Android | power on, no key |
| UEFI → GRUB → Linux | power on, **hold Volume Up once the logo appears** |
| TWRP | phone off, **Power + Volume Up from the start** (or `adb reboot recovery`) |
| Fastboot | phone off, Power + Volume Down |

Volume Up does two jobs; only the timing differs. Held from the start, the
bootloader (ABL) opens recovery. Pressed after the logo, ABL starts the
Android kernel, whose patched entry sees the key and jumps to UEFI.

## How it works

Uses Project-Aloha's **DualBootKernelPatcher**
(https://github.com/Project-Aloha/DualBootKernelPatcher, commit in
`tools/DualBootKernelPatcher.commit`).

1. The stock `boot.img` kernel (a raw ARM64 `Image`, ~42 MB) gets a
   shellcode at its start, and the UEFI FD (`uefi/SM8850_EFI.fd`, 4 MiB,
   built from mu_aloha_platforms) is appended.
2. When ABL starts the kernel, the shellcode runs first:
   - Volume Up **not** pressed → jump to the original kernel entry → Android.
   - Pressed → copy the FD to `0xFF300000` and jump there → UEFI → GRUB on
     the ESP.
3. **Volume Up is TLMM `gpio101`** (active low, pull-up). Register read:
   `0x0F100000 + 101 × 0x1000 + 0x4 = 0x0F165004`, bit 0 (0 = pressed).
   Note: the stock DT node is `pinctrl@f000000`, but the pin registers start
   `0x100000` higher. Reading `0x0F065004` hangs the kernel and the watchdog
   reboots into the unpatched slot, which looks like "Android booted".

`config/DualBoot.Sm8850.cfg`: `StackBase=0xFF300000`, `StackSize=0x00400000`
(the "UEFI FD" region of the myron memory map).

## build-dualboot.py

```sh
python3 -I tools/build-dualboot.py <stock boot.img> <out.img> [--fd uefi/SM8850_EFI.fd]
```

Besides running the patcher (argument order: kernel, fd, out, config,
shellcode; the order on the Aloha web page is wrong) it **rewrites the AVB
footer**. `boot` is chained from `vbmeta` and carries its own footer; ABL
only loads `original_image_size` bytes. With the old footer the UEFI at the
end of the bigger image is cut off and the phone falls into fastboot. The
script updates the hash descriptor (image size + sha256); the signature is
then invalid, which an unlocked bootloader accepts. `fastboot boot` ignores
the footer, so only flashing proves an image works.

It refuses an image that is not header v4, a compressed kernel, an already
patched kernel, or a stock image whose hash does not match its footer.

## Files

| Path | What |
|---|---|
| `tools/build-dualboot.py` | stock boot.img → flashable dual boot image |
| `tools/DualBootKernelPatcher`, `DualBootPatchRemover` | Linux x86_64 builds of the Aloha tools |
| `shellcode/ShellCode.Myron.S`, `.bin` | Volume Up (`0x0F165004`) → UEFI shellcode |
| `config/DualBoot.Sm8850.cfg` | UEFI load address and size |
| `uefi/SM8850_EFI.fd` | myron UEFI (mu_aloha_platforms) |
| `esp/grub.cfg` | GRUB menu, goes to `ESP:/EFI/BOOT/grub.cfg` |
| `esp/grub/` | prebuilt GRUB 2.12 `BOOTAA64.EFI`, `arm64-efi/` modules, 40 px font → `ESP:/EFI/BOOT/` |
| `esp/init` | initramfs `/init` (busybox) |
| `esp/mkinitramfs.py` | builds `ESP:/Boot/initramfs.img` (no root needed) |
| `esp/plymouth-overlay.sh` | optional boot splash for the initramfs |

Undo the dual boot: flash the stock `boot.img` back to the same slot.
