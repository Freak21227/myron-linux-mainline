/* SPDX-License-Identifier: GPL-2.0 */
.include "DummyHead.S"

/* Shell Code for Xiaomi POCO F8 Ultra (myron, SM8850 / Kaanapali)
 *
 * Volume Up is TLMM GPIO 101 (gpio-keys, active low, bias-pull-up in the
 * stock FDT). TLMM GPIO registers start at 0x0F100000 (stock DT node is
 * pinctrl@f000000, but the per-pin tiles are 0x100000 above it; mainline
 * kaanapali.dtsi uses 0x0F100000). REG_SIZE 0x1000, GPIO_IN_OUT at +0x4:
 *   0x0F100000 + 101 * 0x1000 + 0x4 = 0x0F165004, bit 0 = input level.
 * Volume Up held (level 0)  -> UEFI
 * Volume Up released (1)    -> Android kernel
 */
_ShellCodeStart:
    movz    x4, #0x5004
    movk    x4, #0x0F16, lsl #16    // x4 = 0x0F165004 (GPIO 101 IN_OUT)
    ldr     w6, [x4]
    nop
    nop
    and     w6, w6, #1
    cbz     w6, _UEFI               // pressed (0) -> UEFI, else continue to Linux/Android

.include "CommonTail.S"
/* Do not remove the last line  */
