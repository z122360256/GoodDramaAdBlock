#!/usr/bin/env python3
"""Replace absolute CydiaSubstrate dependency with @rpath so LiveContainer can load it."""
import struct
import sys

p = sys.argv[1] if len(sys.argv) > 1 else 'GoodDramaAdBlock.dylib'
b = bytearray(open(p, 'rb').read())
_, _, _, _, ncmds, _, _, _ = struct.unpack_from('<IiiIIIII', b, 0)
off = 32
old = b'/Library/Frameworks/CydiaSubstrate.framework/CydiaSubstrate'
new = b'@rpath/CydiaSubstrate.framework/CydiaSubstrate'
patched = 0
for _ in range(ncmds):
    cmd, cs = struct.unpack_from('<II', b, off)
    if cmd == 0xc:
        noff = struct.unpack_from('<I', b, off + 8)[0]
        start = off + noff
        name = bytes(b[start:off + cs]).split(b'\x00')[0]
        if name == old:
            assert len(new) <= len(name)
            b[start:start + len(new)] = new
            for k in range(len(new), len(name) + 1):
                b[start + k] = 0
            patched += 1
    off += cs
open(p, 'wb').write(b)
print('Patched CydiaSubstrate refs:', patched)
