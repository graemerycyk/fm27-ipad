"""Verify the supplied mac_backdrop executable using generated BC1 blocks only."""
from pathlib import Path
import struct
import subprocess
import sys

if len(sys.argv) != 2 or not __debug__:
    raise SystemExit("usage: python3 tests/test_backdrop.py /path/to/mac_backdrop")
exe = Path(sys.argv[1]).resolve(strict=True)
W, H = 1280, 720


def run(args, payload, valid=True):
    result = subprocess.run([exe, *args], input=payload, capture_output=True, timeout=30)
    if not valid:
        assert result.returncode > 0 and not result.stdout and result.stderr, (args, len(payload))
        return
    if result.returncode:
        raise RuntimeError(result.stderr.decode(errors="replace"))
    assert len(result.stdout) == W * H * 4, len(result.stdout)
    return result.stdout


def block(a, b=0, codes=0):
    return struct.pack("<HHI", a, b, codes)


def pixel(image, x, y):
    return tuple(image[(y * W + x) * 4:(y * W + x + 1) * 4])


def even_fraction(x, width):
    # Integer overlap calculation in output-width units, independent of shader code.
    a, b = x * width, (x + 1) * width
    return sum(min(b, (i + 1) * W) - max(a, i * W)
               for i in range(a // W, (b - 1) // W + 1) if i % 2 == 0) / width


def srgb(value):
    y = 12.92 * value if value <= .0031308 else 1.055 * value ** (1 / 2.4) - .055
    return round(y * 255)


for args in [[], ["1280"], ["3840", "2160"], ["4096x2304"], ["03840"]]:
    run(args, b"", False)

for width in (3840, 4096):
    height = width * 9 // 16
    cols, rows = width // 4, height // 4
    args = [str(width)]
    length = cols * rows * 8
    for count in (0, length - 1, length + 1, length * 2):
        run(args, bytes(count), False)

    # A large asymmetric raster verifies both axes, channel order and row pitch.
    top = block(0xF800) * (cols // 2) + block(0x07E0) * (cols // 2)
    bottom = block(0x001F) * (cols // 2) + block(0xFFFF) * (cols // 2)
    image = run(args, top * (rows // 2) + bottom * (rows // 2))
    a = (bytes((255, 0, 0, 255)) * (W // 2) + bytes((0, 255, 0, 255)) * (W // 2))
    b = (bytes((0, 0, 255, 255)) * (W // 2) + bytes((255, 255, 255, 255)) * (W // 2))
    assert image == a * (H // 2) + b * (H // 2), width

    # Alternating single-pixel stripes detect sRGB-domain averaging, sampling
    # at the wrong phase and discarding partial edges at the 16:5 ratio.
    stripes = block(0xFFFF, 0, 0x44444444) * (cols // 2)
    stripes += block(0xFFFF, 0, 0x55005500) * (cols // 2)
    image = run(args, stripes * rows)
    for x in range(W // 2):
        value = srgb(even_fraction(x, width))
        assert pixel(image, x, 19) == (value, value, value, 255), (width, x)
    for y in range(H):
        value = srgb(even_fraction(y, width))
        assert pixel(image, W - 1, y) == (value, value, value, 255), (width, y)

    # BC1 three-colour mode, alternating red and fully transparent samples.
    stripes = block(0, 0xF800, 0xDDDDDDDD) * (cols // 2)
    stripes += block(0, 0xF800, 0xFFFFFFFF) * (cols // 2)
    image = run(args, stripes * rows)
    for x in range(W // 2):
        alpha = round(255 * even_fraction(x, width))
        assert pixel(image, x, H - 1) == (255, 0, 0, alpha), (width, x)
    assert pixel(image, W - 1, H - 1) == (0, 0, 0, 0)
    print(f"BC1 {width}x{height} passed length, orientation, RGBA, linear-light and alpha checks.")
