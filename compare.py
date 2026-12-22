"""Compare each mapped arm64 __TEXT,__text section without copying an app to disk."""

import hashlib
import json
import mmap
from pathlib import Path
import struct
import sys

ARM64 = 0x0100000C
MH_MAGIC_64 = 0xFEEDFACF
LC_SEGMENT_64 = 0x19
LC_BUILD_VERSION = 0x32
MACOS, IOS = 1, 2


def arm_slice(data, source):
    """Return the arm64 slice offset and size. The iPad output must be thin."""
    if data[:4] == b"\xcf\xfa\xed\xfe":
        return 0, len(data)
    if not source or data[:4] not in (b"\xca\xfe\xba\xbe", b"\xca\xfe\xba\xbf"):
        raise ValueError("expected a Mac Mach-O or thin iPad Mach-O")
    wide = data[3] == 0xBF
    record = struct.Struct(">IIQQII" if wide else ">IIIII")
    count, = struct.unpack_from(">I", data, 4)
    table_end = 8 + record.size * count
    if table_end > len(data):
        raise ValueError("truncated universal header")
    for i in range(count):
        cpu, subtype, start, size, *_ = record.unpack_from(data, 8 + i * record.size)
        if cpu == ARM64 and subtype & 0xFFFFFF in (0, 1):
            if start < table_end or start + size > len(data):
                raise ValueError("invalid arm64 slice")
            return start, size
    raise ValueError("Mac component has no arm64 slice")


def code_range(data, expected):
    base, size = arm_slice(data, expected == MACOS)
    magic, cpu, subtype, _, count, command_bytes = struct.unpack_from("<6I", data, base)
    if magic != MH_MAGIC_64 or cpu != ARM64 or subtype & 0xFFFFFF not in (0, 1):
        raise ValueError("expected arm64")
    pos, end = base + 32, base + 32 + command_bytes
    if end > base + size:
        raise ValueError("truncated load commands")
    platforms, sections = [], []
    for _ in range(count):
        if pos + 8 > end:
            raise ValueError("missing load command")
        cmd, length = struct.unpack_from("<II", data, pos)
        minimum = {LC_SEGMENT_64: 72, LC_BUILD_VERSION: 24, 0x24: 16, 0x25: 16}.get(cmd, 8)
        if length < minimum or length % 8 or pos + length > end:
            raise ValueError("invalid load command size")
        if cmd == LC_BUILD_VERSION:
            platforms.append(struct.unpack_from("<I", data, pos + 8)[0])
        elif cmd in (0x24, 0x25):  # LC_VERSION_MIN_MACOSX / LC_VERSION_MIN_IPHONEOS
            platforms.append(MACOS if cmd == 0x24 else IOS)
        elif cmd == LC_SEGMENT_64:
            nsects, = struct.unpack_from("<I", data, pos + 64)
            if 72 + nsects * 80 > length:
                raise ValueError("truncated section list")
            for i in range(nsects):
                name, seg, _, n, offset = struct.unpack_from("<16s16sQQI", data, pos + 72 + i * 80)
                if name.rstrip(b"\0") == b"__text" and seg.rstrip(b"\0") == b"__TEXT":
                    if not n or base + offset < end or offset + n > size:
                        raise ValueError("invalid __text bounds")
                    sections.append((base + offset, n))
        pos += length
    if pos != end or platforms != [expected] or len(sections) != 1:
        raise ValueError("expected one matching platform and one __TEXT,__text section")
    return sections[0]


def compare(source, staged):
    with source.open("rb") as src, staged.open("rb") as dst, \
            mmap.mmap(src.fileno(), 0, access=mmap.ACCESS_READ) as a, \
            mmap.mmap(dst.fileno(), 0, access=mmap.ACCESS_READ) as b:
        start_a, length = code_range(a, MACOS)
        start_b, other = code_range(b, IOS)
        if length != other:
            raise ValueError("__text size changed")
        digest = hashlib.sha256()
        chunk = 1024 * 1024
        for i in range(0, length, chunk):
            n = min(chunk, length - i)
            original = a[start_a + i:start_a + i + n]
            if original != b[start_b + i:start_b + i + n]:
                raise ValueError("__text bytes changed")
            digest.update(original)
        return length, digest.hexdigest()


def component(root, relative):
    if not isinstance(relative, str) or not relative or Path(relative).is_absolute() or ".." in Path(relative).parts:
        raise ValueError("expected a relative component path")
    path = (root / relative).resolve(strict=True)
    if root not in path.parents or not path.is_file():
        raise ValueError("component outside its app or not a regular file")
    return path


def unique_pairs(items):
    if len(dict(items)) != len(items):
        raise ValueError("duplicate source in components.json")
    return dict(items)


def verify(dest, game):
    source_root = (game / "Contents").resolve(strict=True)
    staged_root = (dest / "FM27.app").resolve(strict=True)
    manifest = json.loads((dest / "components.json").read_bytes(), object_pairs_hook=unique_pairs)
    if not isinstance(manifest, dict) or not manifest:
        raise ValueError("expected a nonempty components.json mapping")
    sources, targets = set(), set()
    for name, target in manifest.items():
        src = component(source_root, name)
        dst = component(staged_root, target)
        if src in sources or dst in targets or src.samefile(dst):
            raise ValueError("duplicate or aliased component")
        sources.add(src)
        targets.add(dst)
        try:
            size, digest = compare(src, dst)
        except (ValueError, struct.error) as error:
            raise ValueError(f"{name}: {error}") from error
        print(f"{name} -> {target}: {size} bytes of arm64 __TEXT,__text identical (SHA-256 {digest})")
    print(f"Verified {len(manifest)} native components.")


if __name__ == "__main__":
    if len(sys.argv) != 3:
        sys.exit('Usage: bash compare.sh BUILD_DIRECTORY "/path/to/fm.app"')
    try:
        verify(Path(sys.argv[1]), Path(sys.argv[2]))
    except OSError as exc:
        sys.exit(f"Unable to read a component or manifest ({exc.strerror}).")
    except (ValueError, struct.error) as exc:
        sys.exit(f"Native code comparison failed: {exc}")
