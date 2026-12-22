"""Run against generated block data. No app or game files are needed."""
import struct
import subprocess
from pathlib import Path
import sys

exe = Path(sys.argv[1]).resolve(strict=True)

def check(fmt, n, data, valid=True):
    result = subprocess.run([exe, fmt, str(n)], input=data, capture_output=True)
    if not valid:
        assert result.returncode and not result.stdout, (fmt, n)
        return
    if result.returncode:
        raise RuntimeError(result.stderr.decode())
    return result.stdout

for fmt, size, raw in [('bc6h',1024,b''), ('bad',2048,b''), ('bc1',2047,b''),
                       ('bc1',1024,bytes(3*1024*1024+1))]:
    check(fmt, size, raw, False)
for n in [1024,2048]:
    count=(n//4)**2
    out=check('bc6h',n,bytes(6*count*16))
    assert out==struct.pack('<4e',0,0,0,1)*(6*count)
    # Black, white, primaries and half white/black. Last face verifies
    # averaging in linear light (sRGB 188), not averaging code values (128).
    cases=[(0,0,0,(0,0,0)),(65535,0,0,(255,255,255)),(63488,0,0,(255,0,0)),
           (2016,0,0,(0,255,0)),(31,0,0,(0,0,255)),(65535,0,0x44444444,(188,188,188))]
    raw=b''.join(struct.pack('<HHI',a,b,c)*count for a,b,c,_ in cases)
    out=check('bc1',n,raw)
    assert out==b''.join(bytes((*rgb,255))*count for *_,rgb in cases)
    print(f'BC6H black and BC1 color/linear-light checks passed at {n}.')

# The top-left, top-right and bottom-left blocks must remain in place.
# Transparent black exercises BC1 three-colour alpha handling.
edge = 1024
row = edge // 4
blocks = bytearray(row * row * 6 * 8)
expected = bytearray(bytes((0, 0, 0, 255)) * (row * row * 6))
for idx, color, code, rgba in [
    (0, 63488, 0, b'\xff\0\0\xff'),
    (row-1, 2016, 0, b'\0\xff\0\xff'),
    (row*(row-1), 31, 0, b'\0\0\xff\xff'),
    (6*row*row-1, 0, 0xffffffff, bytes(4)),
]:
    struct.pack_into('<HHI', blocks, idx * 8, color, 0, code)
    expected[4*idx:4*idx+4] = rgba
assert check('bc1', edge, blocks) == expected
print('Lighting face order, orientation and transparency passed.')

# A BC3 block with alpha 123 and an equal mix of black and white pixels.
for edge in (1024,2048):
    count=(edge//4)**2
    pixels=struct.pack("<QHHI",123,65535,0,0x44444444)*count
    for fmt,level in [("bc3",128),("bc3srgb",188)]:
        assert check(fmt,edge,pixels)==bytes((level,level,level,123))*count
        check(fmt,edge,pixels[:-1],False)
print('BC3 colour, alpha and length checks passed.')
