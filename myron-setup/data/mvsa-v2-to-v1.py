#!/usr/bin/env python3
# SPDX-License-Identifier: GPL-2.0
"""Turn a Phonewave voice profile v2 (MVSA, board part) into v1, the format
the nx809j q6apm-voice kernel code reads: the board part (6 u32) is dropped,
the kernel keeps those values in q6apm-voice-backend.h."""
import struct, sys
d = open(sys.argv[1], 'rb').read()
magic, ver, glen, ncmd = struct.unpack_from('<4I', d, 0)
assert magic == 0x4153564d and ver == 2, (hex(magic), ver)
board = struct.unpack_from('<6I', d, 16)
print('dropping board part', board, file=sys.stderr)
open(sys.argv[2], 'wb').write(struct.pack('<4I', magic, 1, glen, ncmd) + d[16 + 24:])
