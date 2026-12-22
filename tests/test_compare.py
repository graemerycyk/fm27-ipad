"""Exercise the release verification command using synthetic Mach-O fixtures."""

import json
from pathlib import Path
import struct
import subprocess
import tempfile
import unittest


COMPARE = Path(__file__).resolve().parents[1] / "compare.sh"
ARM64 = 0x0100000C
X86_64 = 0x01000007


def thin(platform, text=b"synthetic text", cpu=ARM64, offset=256):
    header = struct.pack("<8I", 0xFEEDFACF, cpu, 0, 2, 2, 176, 0, 0)
    build = struct.pack("<6I", 0x32, 24, platform, 0, 0, 0)
    segment = struct.pack("<II16sQQQQIIII", 0x19, 152, b"__TEXT", 0, 4096,
                          0, offset + len(text), 5, 5, 1, 0)
    section = struct.pack("<16s16sQQ8I", b"__text", b"__TEXT", offset, len(text), offset, *([0] * 7))
    return (header + build + segment + section).ljust(offset, b"\0") + text


def universal(arm, wide=False):
    other = thin(1, b"unrelated Intel code", X86_64)
    header = struct.pack(">II", 0xCAFEBABF if wide else 0xCAFEBABE, 2)
    for cpu, pos, size in [(X86_64, 4096, len(other)), (ARM64, 8192, len(arm))]:
        header += (struct.pack(">IIQQII", cpu, 0, pos, size, 12, 0) if wide else
                   struct.pack(">IIIII", cpu, 0, pos, size, 12))
    return (header.ljust(4096, b"\0") + other).ljust(8192, b"\0") + arm


class TestCompare(unittest.TestCase):
    def setUp(self):
        temp = tempfile.TemporaryDirectory(prefix="fm27-compare-")
        self.addCleanup(temp.cleanup)
        base = Path(temp.name)
        self.game = base / "demo.app"
        self.dest = base / "staged build"
        self.sources = self.game / "Contents"
        self.targets = self.dest / "FM27.app"
        self.src = self.sources / "MacOS" / "Game Name"
        self.dst = self.targets / "FM27"
        self.src.parent.mkdir(parents=True)
        self.targets.mkdir(parents=True)
        self.src.write_bytes(thin(1))
        self.dst.write_bytes(thin(2, offset=512))
        self.manifest = self.dest / "components.json"
        self.mapping = {"MacOS/Game Name": "FM27"}
        self.manifest.write_text(json.dumps(self.mapping))

    def check_result(self, expected):
        result = subprocess.run(["bash", str(COMPARE), str(self.dest), str(self.game)],
                                cwd=self.dest, capture_output=True, text=True)
        self.assertEqual(result.returncode, 0 if expected else 1, result.stdout + result.stderr)
        self.assertNotIn("Traceback", result.stderr)
        return result

    def test_unchanged_thin_and_universal(self):
        for original in (thin(1), universal(thin(1)), universal(thin(1), True)):
            self.src.write_bytes(original)
            self.assertIn("identical", self.check_result(True).stdout)

    def test_every_component_checked(self):
        self.mapping["native.bundle"] = "Frameworks/native.dylib"
        self.manifest.write_text(json.dumps(self.mapping))
        (self.sources / "native.bundle").write_bytes(universal(thin(1)))
        staged = self.targets / "Frameworks/native.dylib"
        staged.parent.mkdir()
        staged.write_bytes(thin(2))
        self.assertIn("Verified 2", self.check_result(True).stdout)
        staged.write_bytes(thin(2, b"Synthetic text"))
        self.assertIn("bytes changed", self.check_result(False).stderr)

    def test_incorrect_output(self):
        for bad in (thin(1), thin(2, cpu=X86_64), thin(2)[:-1], thin(2, b""), thin(2, b"new"),
                    universal(thin(2)), thin(2)[:16], b""):
            self.dst.write_bytes(bad)
            self.check_result(False)

    def test_bad_manifest(self):
        for bad in ("{}", "[]", "invalid", '{"MacOS/Game Name":"FM27","MacOS/Game Name":"FM27"}',
                    '{"MacOS/Game Name":"../FM27.app/FM27"}',
                    json.dumps({"MacOS/Game Name": str(self.dst)})):
            self.manifest.write_text(bad)
            self.check_result(False)

    def test_escaped_symlink(self):
        moved = self.dest / "copy"
        self.dst.rename(moved)
        self.dst.symlink_to(moved)
        self.check_result(False)


if __name__ == "__main__":
    unittest.main()
