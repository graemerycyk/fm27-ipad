"""Exercise build guards with temporary fixtures. No game or signing key required."""
import ast
import datetime
import json
import os
from pathlib import Path
import plistlib
import re
import subprocess
import struct
import sys
import tempfile
import unittest
from unittest.mock import patch

ROOT = Path(__file__).resolve().parents[1]
sys.path[:0] = [str(ROOT), str(ROOT / "tools")]
import convert_app
import device
import gap
import layout
import macho
import prepare
import verify_layout


class BuildTests(unittest.TestCase):
    def test_optional_codecs_require_weak_link_in_eos(self):
        lib = "libEOSSDK-Mac-Shipping.dylib"
        dep = "@rpath/libogg.dylib"
        headers = "  cmd LC_LOAD_WEAK_DYLIB\n  cmdsize 48\n  name " + dep + " (offset 24)\n"
        self.assertTrue(verify_layout.optional_codec(lib, dep, headers))
        self.assertFalse(verify_layout.optional_codec(lib, dep, headers.replace("_WEAK", "")))
        self.assertFalse(verify_layout.optional_codec("other", dep, headers))
        self.assertFalse(verify_layout.optional_codec(lib, "@rpath/libvorbis.dylib", headers))
        self.assertFalse(verify_layout.optional_codec(lib, "@rpath/other.dylib", headers.replace("libogg", "other")))

    def setUp(self):
        tmp = tempfile.TemporaryDirectory()
        self.addCleanup(tmp.cleanup)
        self.root = Path(tmp.name).resolve()

    def test_source_and_documentation(self):
        for pattern in ("*.py", "tools/*.py", "tests/*.py"):
            for path in ROOT.glob(pattern):
                ast.parse(path.read_text())
        self.assertIn("groups", json.loads((ROOT / "icon.json").read_text()))
        if (ROOT / "README.md").is_file():
            for example in re.findall(r"^\x60{3}sh\n(.*?)^\x60{3}", (ROOT / "README.md").read_text(), re.M | re.S):
                subprocess.run(["bash", "-n"], input=example, text=True, check=True)

    def test_foreign_game_version(self):
        (self.root / "data").mkdir()
        app = self.root / "fm.app"
        exe = app / "Contents" / "MacOS" / "Football Manager 27"
        exe.parent.mkdir(parents=True)
        exe.write_text("synthetic input")
        result = subprocess.run(
            ["bash", str(ROOT / "build.sh"), str(app)], text=True, capture_output=True,
            env=dict(os.environ, FM27_HOME=str(self.root)))
        self.assertEqual(result.returncode, 2)
        self.assertIn("Unsupported game executable", result.stderr)

    def test_framework_links(self):
        fw = self.root / "Sample.framework"
        current = fw / "Versions" / "Current"
        (fw / "Versions" / "A").mkdir(parents=True)
        current.symlink_to("A")
        convert_app.validate_staging(fw)
        current.unlink()
        current.symlink_to("../../")
        with self.assertRaises(SystemExit):
            convert_app.validate_staging(fw)
        with self.assertRaises(SystemExit):
            convert_app.flatten_framework(str(fw))

    def test_incomplete_binary(self):
        path = self.root / "short"
        path.write_bytes(b"short")
        with self.assertRaises(ValueError):
            macho.align_string_pool(path)

    def test_burst_layout_preserves_sections(self):
        path = self.root / "lib_burst_generated.bundle"
        for size in (40, 184):
            header = struct.pack("<8I", 0xFEEDFACF, 0x0100000C, 0, 6, 1, size, 0, 0)
            ident = struct.pack("<6I", 13, size, 24, 0, 0, 0) + b"/build/fixture\0"
            original = header + ident.ljust(size, b"\0") + b"original section bytes"
            path.write_bytes(original)
            if size == 40:
                with self.assertRaisesRegex(ValueError, "Insufficient"):
                    macho.link_burst_system(path)
                self.assertEqual(path.read_bytes(), original)
                continue
            self.assertTrue(macho.link_burst_system(path))
            staged = path.read_bytes()
            self.assertEqual(len(staged), len(original))
            self.assertEqual(staged[32+size:], original[32+size:])
            self.assertIn(b"/usr/lib/libSystem.B.dylib\0", staged)
            self.assertEqual(struct.unpack_from("<2I", staged, 16), (2, size))
            self.assertFalse(macho.link_burst_system(path))
            self.assertEqual(path.read_bytes(), staged)

    def test_unity_data_exports(self):
        constants = ["_NSAccessibilityGroupRole", "_NSAccessibilitySearchFieldSubrole",
                     "_AVCaptureSessionPreset320x240", "_NSAccessibilityAnnouncementKey"]
        function = "_NSAccessibilityPostNotificationWithUserInfo"
        for sym in constants:
            self.assertTrue(convert_app.DATA_NAME.search(sym))
            self.assertTrue(convert_app.STRING_CONSTANT.search(sym))
        self.assertFalse(convert_app.DATA_NAME.search(function))
        source = convert_app.gen_stub_source("AppKit", constants + [function],
                                           dict.fromkeys(constants, "data"), {})
        self.assertEqual(source.count("NSString *shim_d"), len(constants))
        self.assertEqual(source.count("void *shim_f"), 2)

    def test_dyld_imports(self):
        output = ("    0x000a  _PlayerMain  (from UnityPlayer)\n"
                  "    0x000B  _optional [weak-import] (from libSystem)\n"
                  "    _other  (from Metal) [weak-import]\n")
        self.assertEqual(gap.parse_imports(output), [
            ("UnityPlayer", "_PlayerMain", False),
            ("libSystem", "_optional", True), ("Metal", "_other", True)])

    def test_native_layout(self):
        self.assertEqual(len(set(layout.COMPONENTS.values())), len(layout.COMPONENTS))
        for path in list(layout.COMPONENTS) + list(layout.COMPONENTS.values()):
            self.assertFalse(Path(path).is_absolute())
            self.assertNotIn("..", Path(path).parts)
        for fw in layout.FRAMEWORKS:
            ref = f"@rpath/{fw}.framework/Versions/A/{fw}"
            self.assertEqual(layout.local_dylib(ref), f"@rpath/{fw}.dylib")
        self.assertEqual(layout.local_dylib("@executable_path/../Frameworks/UnityPlayer.dylib"),
                         "@rpath/UnityPlayer.dylib")
        for bundle, name in layout.BUNDLES.items():
            source = f"PlugIns/{bundle}.bundle/Contents/MacOS/{name}"
            self.assertEqual(layout.COMPONENTS[source], f"Frameworks/{name}.dylib")
        self.assertIsNone(layout.local_dylib("/System/Library/Frameworks/AppKit.framework/AppKit"))

    def test_private_copy_does_not_change_origin(self):
        src, dest = self.root / "original", self.root / "staged"
        src.write_bytes(b"original data")
        layout.clone_resource(src, dest)
        self.assertNotEqual(src.stat().st_ino, dest.stat().st_ino)
        self.assertEqual(src.read_bytes(), dest.read_bytes())
        dest.write_bytes(b"changed")
        self.assertEqual(src.read_bytes(), b"original data")

    def test_only_one_authorized_usb_ipad(self):
        tablet = {"hardwareProperties": {"deviceType": "iPad", "udid": "test", "productType": "iPad8,10"},
                  "connectionProperties": {"transportType": "wired"}, "identifier": "test-device"}
        wifi = dict(tablet, connectionProperties={"transportType": "localNetwork"})
        self.assertEqual(device.select_device([wifi, tablet], ["test"], "iPad8,10"), "test-device")
        for devices, allowed, model in [([wifi], ["test"], None), ([tablet], ["unknown"], None),
                                         ([tablet, tablet], ["test"], None), ([tablet], ["test"], "iPad1,1")]:
            with self.assertRaises(ValueError):
                device.select_device(devices, allowed, model)

    def test_install_needs_unlocked_idle_device(self):
        for locked, processes, expected in [(True, [], False), (False, None, False),
                                             (False, [{"name": "/example/FM27.app/FM27"}], False),
                                             (False, [{"name": "/example/Sample.app/Sample"}], True)]:
            def read(*args):
                return {"passcodeRequired": locked, "runningProcesses": processes, "devices": []}

            with patch("builtins.print"), patch.object(sys, "argv", ["device.py", str(self.root), "--install"]), \
                 patch.object(device, "check_package", return_value=[]), \
                 patch.object(device, "select_device", return_value="target"), \
                 patch.object(device, "query", side_effect=read), \
                 patch.object(subprocess, "run") as run:
                if expected:
                    device.main()
                else:
                    with self.assertRaises(SystemExit):
                        device.main()
                self.assertEqual(any("install" in c.args[0] for c in run.call_args_list), expected)

    def test_unrecognized_install_is_rejected(self):
        (self.root / "Info.plist").write_bytes(plistlib.dumps({
            "CFBundleIdentifier": layout.EXPECTED_ID,
            "CFBundleShortVersionString": "0", "CFBundleExecutable": layout.MAC_EXE,
            "NSPrincipalClass": "PlayerApplication"}))
        with self.assertRaisesRegex(ValueError, "Unexpected FM27"):
            layout.validate_metadata(self.root)
        with self.assertRaisesRegex(ValueError, "separate app"):
            layout.stage(self.root, self.root / "nested.app", self.root, {})

    def test_no_signing_inputs(self):
        with self.assertRaisesRegex(SystemExit, "embedded profile"):
            prepare.prepare(self.root, self.root)

    def test_expired_or_mismatched_profile(self):
        app = self.root / "Development.app"
        app.mkdir()
        (app / "embedded.mobileprovision").write_bytes(b"fixture")
        (app / "Info.plist").write_bytes(plistlib.dumps({
            "CFBundleIdentifier": "example.local.app",
            "CFBundleSupportedPlatforms": ["iPhoneOS"],
        }))
        now = datetime.datetime.now(datetime.timezone.utc).replace(tzinfo=None)
        for days, reason in ((-1, "expired"), (1, "must match")):
            profile = {"Entitlements": {"get-task-allow": True}, "ProvisionedDevices": ["test"],
                       "ExpirationDate": now + datetime.timedelta(days=days), "TeamIdentifier": ["other"]}
            replies = [b"", plistlib.dumps(profile), plistlib.dumps({"get-task-allow": True})]
            with patch.object(prepare, "output", side_effect=replies):
                with self.assertRaisesRegex(SystemExit, reason):
                    prepare.prepare(app, self.root)
        self.assertFalse((self.root / "identity").exists())


if __name__ == "__main__":
    unittest.main()
