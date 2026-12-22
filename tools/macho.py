"""Small layout repairs for thin arm64 binaries, before signing."""
import struct
from pathlib import Path


def link_burst_system(path):
    """Add the iOS libSystem dependency in the space reserved for Burst's Mac ID."""
    path = Path(path)
    data = bytearray(path.read_bytes())
    if len(data) < 32:
        raise ValueError("Truncated Burst header")
    magic, cpu, _, kind, count, length = struct.unpack_from("<6I", data)
    pos, end = 32, 32 + length
    if (magic, cpu, kind) != (0xFEEDFACF, 0x0100000C, 6) or end > len(data):
        raise ValueError("Expected an ARM64 Burst dylib")
    identity = None
    for _ in range(count):
        if pos + 8 > end:
            raise ValueError("Truncated Burst command")
        cmd, size = struct.unpack_from("<II", data, pos)
        if size < 8 or size % 8 or pos + size > end:
            raise ValueError("Invalid Burst command")
        if cmd == 0xC:  # LC_LOAD_DYLIB already exists
            return False
        if cmd == 0xD:
            if identity or size < 24:
                raise ValueError("Invalid Burst install name")
            identity = pos, size
        pos += size
    if pos != end or not identity:
        raise ValueError("Missing Burst install name")
    pos, size = identity
    name = b"@executable_path/Mac/Contents/PlugIns/lib_burst_generated.bundle\0"
    dep = b"/usr/lib/libSystem.B.dylib\0"
    new_size = (24 + len(name) + 7) & ~7
    if size - new_size < 24 + len(dep):
        raise ValueError("Insufficient Burst header space for libSystem")
    # Split only the original LC_ID_DYLIB. All section and file offsets stay fixed.
    own = struct.pack("<III", 0xD, new_size, 24) + data[pos+12:pos+24] + name
    system = struct.pack("<6I", 0xC, size-new_size, 24, 0, 1319 << 16, 1 << 16) + dep
    data[pos:pos+size] = own.ljust(new_size, b"\0") + system.ljust(size-new_size, b"\0")
    struct.pack_into("<I", data, 16, count + 1)
    path.write_bytes(data)
    return True


def align_string_pool(path):
    """Align LC_SYMTAB strings using trailing padding before the code signature.

    Return whether the file changed. Refuse layouts requiring other data to move.
    The caller must sign the modified binary again.
    """
    path = Path(path)
    data = bytearray(path.read_bytes())
    if len(data) < 32 or data[:4] != b"\xcf\xfa\xed\xfe":
        raise ValueError("expected a thin little-endian Mach-O 64 binary")
    ncmds, sizeofcmds = struct.unpack_from("<II", data, 16)
    end = 32 + sizeofcmds
    if end > len(data):
        raise ValueError("truncated Mach-O load commands")
    symtab = signature = linkedit = None
    offset = 32
    for _ in range(ncmds):
        if offset + 8 > end:
            raise ValueError("truncated Mach-O load command")
        cmd, size = struct.unpack_from("<II", data, offset)
        minimum = {2: 24, 0x1d: 16, 0x19: 72}.get(cmd, 8)
        if size < minimum or offset + size > end:
            raise ValueError("invalid Mach-O load command size")
        if cmd == 2:  # LC_SYMTAB
            symtab = offset
        elif cmd == 0x1d:  # LC_CODE_SIGNATURE
            signature = struct.unpack_from("<I", data, offset + 8)[0]
        elif cmd == 0x19 and data[offset + 8:offset + 24].rstrip(b"\0") == b"__LINKEDIT":
            linkedit = struct.unpack_from("<QQ", data, offset + 40)
        offset += size
    if symtab is None:
        return False
    stroff, strsize = struct.unpack_from("<II", data, symtab + 16)
    padding = -stroff % 8
    if not strsize or not padding:
        return False
    pool_end = stroff + strsize
    boundary = signature if signature is not None else len(data)
    # Only consume the alignment padding at the end of LINKEDIT's string pool.
    if (linkedit is None or stroff < max(end, linkedit[0])
            or boundary > min(len(data), sum(linkedit))
            or boundary != (pool_end + 7) // 8 * 8
            or pool_end + padding > boundary
            or any(data[pool_end:boundary])):
        raise ValueError(f"cannot align string pool using trailing padding: {path.name}")
    data[stroff + padding:pool_end + padding] = data[stroff:pool_end]
    data[stroff:stroff + padding] = bytes(padding)
    struct.pack_into("<I", data, symtab + 16, stroff + padding)
    path.write_bytes(data)
    return True
