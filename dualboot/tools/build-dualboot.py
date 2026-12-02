#!/usr/bin/env python3
# SPDX-License-Identifier: GPL-2.0
"""
POCO F8 Ultra (myron): build the Android/UEFI dual boot image.

Usage:
  python3 -I dualboot/tools/build-dualboot.py <stock boot.img> <out.img> [--fd uefi/SM8850_EFI.fd]

Steps:
  1. Take the kernel out of the stock boot.img (header v4). It must be a raw
     ARM64 Image (not compressed).
  2. Patch it with DualBootKernelPatcher: shellcode at the start (Volume Up =
     UEFI), the UEFI FD at the end. Argument order: kernel, fd, out, config,
     shellcode (the order on the Project-Aloha web page is wrong).
  3. Rebuild the boot image with the original header (cmdline, os_version...).
  4. Rewrite the AVB footer: boot is chained from vbmeta and carries its own
     footer, and ABL only loads original_image_size bytes from the partition.
     Without this the end of the bigger image (the UEFI) is cut off and the
     phone drops to fastboot. The hash descriptor's image_size and digest are
     updated; the signature becomes invalid, which an unlocked bootloader
     accepts.
  5. Pad the output to the partition size (same size as the stock image).

`fastboot boot` does not read the AVB footer, so only flashing the image
proves it works. Undo: flash the stock boot.img back.
"""
import argparse, hashlib, os, struct, subprocess, sys, tempfile

HERE = os.path.dirname(os.path.abspath(__file__))
ROOT = os.path.dirname(HERE)


def die(msg):
    sys.exit("ERROR: " + msg)


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("boot")
    ap.add_argument("out")
    ap.add_argument("--fd", default=os.path.join(ROOT, "uefi", "SM8850_EFI.fd"))
    ap.add_argument("--cfg", default=os.path.join(ROOT, "config", "DualBoot.Sm8850.cfg"))
    ap.add_argument("--shellcode", default=os.path.join(ROOT, "shellcode", "ShellCode.Myron.bin"))
    ap.add_argument("--patcher", default=os.path.join(HERE, "DualBootKernelPatcher"))
    a = ap.parse_args()

    o = open(a.boot, "rb").read()
    PS = len(o)  # partition size (full partition dump made with dd)
    if o[:8] != b"ANDROID!":
        die("not an Android boot image")
    ksz, rsz, osv, hsz = struct.unpack("<4I", o[8:24])
    hv = struct.unpack("<I", o[40:44])[0]
    if hv != 4 or hsz != 1584 or rsz != 0:
        die(f"unexpected header: v{hv} header={hsz} ramdisk={rsz}")
    kernel = o[4096:4096 + ksz]
    if kernel[56:60] != b"ARMd":
        die("kernel is not a raw ARM64 Image (compressed?)")
    if kernel[0x20:0x28] == struct.pack("<Q", 0xFF300000):
        die("this kernel already looks patched; give the STOCK boot.img")

    # AVB footer (stock)
    f = o[-64:]
    if f[:4] != b"AVBf":
        die("the stock image has no AVB footer")
    _, _, oisz, vbo, vbs = struct.unpack(">II QQQ", f[4:36])

    with tempfile.TemporaryDirectory() as td:
        kin, kout = os.path.join(td, "kernel"), os.path.join(td, "kernel.patched")
        open(kin, "wb").write(kernel)
        r = subprocess.run([a.patcher, kin, a.fd, kout, a.cfg, a.shellcode],
                           capture_output=True, text=True)
        if r.returncode or "successfully" not in r.stdout:
            die("patcher failed:\n" + r.stdout + r.stderr)
        kp = open(kout, "rb").read()

    fd = open(a.fd, "rb").read()
    if not kp.endswith(fd):
        die("the FD was not appended to the kernel")

    hdr = bytearray(o[:1584])
    struct.pack_into("<I", hdr, 8, len(kp))
    img = bytes(hdr) + b"\0" * (4096 - 1584) + kp + b"\0" * ((-len(kp)) % 4096)

    # copy of the vbmeta in the footer: update the boot hash descriptor
    vb = bytearray(o[vbo:vbo + vbs])
    if vb[:4] != b"AVB0":
        die("footer vbmeta is corrupt")
    auth, _aux = struct.unpack(">QQ", vb[12:28])
    do, ds = struct.unpack(">QQ", vb[96:112])
    A = 256 + auth
    off, done = do, False
    while off < do + ds:
        tag, nb = struct.unpack(">QQ", vb[A + off:A + off + 16])
        b = A + off + 16
        if tag == 2:  # hash descriptor
            pl, sl, dl = struct.unpack(">III", vb[b + 40:b + 52])
            name = vb[b + 116:b + 116 + pl].decode()
            algo = vb[b + 8:b + 40].rstrip(b"\0").decode()
            salt = bytes(vb[b + 116 + pl:b + 116 + pl + sl])
            dig = b + 116 + pl + sl
            if name == "boot":
                if algo != "sha256":
                    die("unexpected hash algorithm " + algo)
                if hashlib.sha256(salt + o[:oisz]).digest() != bytes(vb[dig:dig + dl]):
                    die("the stock image hash does not match (parse error?)")
                struct.pack_into(">Q", vb, b, len(img))
                vb[dig:dig + dl] = hashlib.sha256(salt + img).digest()
                done = True
        off += 16 + nb
    if not done:
        die("no boot hash descriptor in the footer vbmeta")

    if len(img) % 4096 or len(img) + vbs + 64 > PS:
        die("the image does not fit in the partition")
    out = bytearray(PS)
    out[:len(img)] = img
    out[len(img):len(img) + vbs] = vb
    out[-64:] = b"AVBf" + struct.pack(">II", 1, 0) + \
        struct.pack(">QQQ", len(img), len(img), vbs) + b"\0" * 28
    open(a.out, "wb").write(out)
    print(f"done: {a.out}  kernel {ksz} -> {len(kp)} bytes, image {len(img)}, "
          f"partition {PS}, md5 {hashlib.md5(out).hexdigest()}")


if __name__ == "__main__":
    main()
