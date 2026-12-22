"""Exercise transfer.py against a synthetic app data container. No device access."""
from contextlib import redirect_stdout
import io
import json
from pathlib import Path
import plistlib
import shutil
import subprocess
import sys
import tempfile
import unittest
from unittest.mock import patch

sys.path.insert(0, str(Path(__file__).resolve().parents[1]))
import transfer as t


class Transfers(unittest.TestCase):
    def setUp(self):
        scratch = tempfile.TemporaryDirectory()
        self.addCleanup(scratch.cleanup)
        self.root = Path(scratch.name)
        self.docs = self.root / "Documents"
        self.mock(Path, "home", return_value=self.root)
        fake_repo = patch.object(t, "__file__", str(self.root / "project" / "transfer.py"))
        fake_repo.start()
        self.addCleanup(fake_repo.stop)
        self.pad = self.root / "container"
        (self.pad / "Documents").mkdir(parents=True)
        (self.pad / t.SUPPORT).mkdir(parents=True)
        self.source = self.root / "career.fm"
        self.source.write_bytes(b"career")
        self.app = self.root / "FM27.app"
        self.app.mkdir()
        self.bundle = "example.fm27dev"
        self.config = dict(CFBundleIdentifier=self.bundle, SHIMPathRedirects=t.device.split_assets.REDIRECTS,
                           SHIMAssetVersion=t.device.layout.VERSION, CFBundleVersion="1",
                           CFBundleShortVersionString="27")
        (self.app / "Info.plist").write_bytes(plistlib.dumps(self.config))
        self.props = {"deviceType": "iPad", "udid": "allowed", "productType": "model"}
        self.wired = {"hardwareProperties": self.props, "connectionProperties": {"transportType": "wired"},
                      "identifier": "target"}
        self.apps = [{"name": "FM27", "bundleIdentifier": self.bundle, "version": "27", "bundleVersion": "1"}]
        self.running = []
        self.locked = False
        self.devices = [self.wired]
        self.uploads = []
        self.corrupt = False
        self.output = io.StringIO()
        redirect = redirect_stdout(self.output)
        redirect.__enter__()
        self.addCleanup(redirect.__exit__, None, None, None)
        self.sign = self.mock(subprocess, "run")
        self.mock(subprocess, "check_output", side_effect=AssertionError("Unexpected tool invocation"))
        self.mock(t.device, "check_package", return_value=["allowed"])
        self.mock(t, "query", side_effect=self.query)
        self.mock(t, "call", side_effect=self.copy)

    def mock(self, obj, name, **options):
        p = patch.object(obj, name, **options)
        self.addCleanup(p.stop)
        return p.start()

    def query(self, *args):
        if args[:2] == ("list", "devices"):
            return {"devices": self.devices}
        self.assertEqual(args[:2], ("device", "info"))
        if args[2] != "files":
            return {"apps": self.apps, "passcodeRequired": self.locked, "runningProcesses": self.running}
        folder = self.pad / args[args.index("--subdirectory") + 1]
        paths = folder.rglob("*") if "--recurse" in args else folder.iterdir()
        return {"files": [{"relativePath": str(p.relative_to(folder)),
                           "resources": {"isDirectory": p.is_dir(), "isSymbolicLink": p.is_symlink()},
                           "metadata": {"size": p.stat().st_size}} for p in paths]}

    def copy(self, *args, timeout=60):
        self.assertEqual(args[:2], ("device", "copy"))
        src, dst = (Path(args[args.index(key) + 1]) for key in ("--source", "--destination"))
        if args[2] == "to":
            self.assertFalse(dst.is_absolute())
            dst = self.pad / dst
            self.assertFalse(dst.exists(), "Must never upload onto an existing destination")
            self.uploads.append(dst)
        else:
            self.assertEqual(args[2], "from")
            self.assertFalse(src.is_absolute())
            src = self.pad / src
        if src.is_dir():
            shutil.copytree(src, dst)
        else:
            shutil.copyfile(src, dst)
        if self.corrupt and args[2] == "from":
            dst.write_bytes(b"broken")

    def test_select_signed_installed_wired_target(self):
        domain = t.destination(self.app, "model")
        self.sign.assert_called_once_with(["codesign", "--verify", "--deep", "--strict", str(self.app)],
                                          check=True, stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL)
        self.assertEqual(domain, ["--device", "target", "--domain-type", "appDataContainer",
                                  "--domain-identifier", self.bundle])
        for attr, value in (("locked", True), ("running", [{"executable": "/FM27.app/FM27"}]),
                            ("devices", []), ("devices", [self.wired] * 2), ("apps", []),
                            ("apps", [dict(self.apps[0], bundleVersion="2")])):
            with self.subTest(attr=attr), patch.object(self, attr, value), self.assertRaises(SystemExit):
                t.destination(self.app, None)
        with patch.dict(self.wired["connectionProperties"], transportType="localNetwork"), self.assertRaises(SystemExit):
            t.destination(self.app, None)
        with patch.dict(self.props, udid="unknown"), self.assertRaises(SystemExit):
            t.destination(self.app, None)
        self.sign.side_effect = subprocess.CalledProcessError(1, str(self.app))
        with self.assertRaises(SystemExit) as failure:
            t.destination(self.app, None)
        self.assertNotIn(str(self.app), str(failure.exception))
        self.assertEqual(self.uploads, [])

    def make_assets(self):
        assets = self.root / "FM27Assets"
        for name in ("Database", "StreamingAssets"):
            (assets / name).mkdir(parents=True)
            (assets / name / "item").write_bytes(b"data")
        (assets / "version.txt").write_text(t.device.layout.VERSION + "\n")
        manifest = {str(p.relative_to(assets)): p.stat().st_size for p in assets.rglob("*") if p.is_file()}
        (self.root / "asset-sizes.json").write_text(json.dumps(manifest))
        return assets

    def test_one_time_assets_and_wrong_version_of_same_length(self):
        folder = self.make_assets()
        t.transfer_assets([], folder)
        t.transfer_assets([], folder)
        remote = self.pad / t.ASSETS
        self.assertEqual(self.uploads, [remote])
        version = remote / "version.txt"
        version.write_bytes(b"x" * version.stat().st_size)
        with self.assertRaises(SystemExit):
            t.transfer_assets([], folder)
        self.assertEqual(self.uploads, [remote])

    def test_partial_assets_or_unexpected_local_files(self):
        folder = self.make_assets()
        (self.pad / t.ASSETS).mkdir()
        with self.assertRaises(SystemExit):
            t.transfer_assets([], folder)
        (folder / "Database" / "item").write_bytes(b"changed")
        with self.assertRaises(SystemExit):
            t.local_assets(folder)
        (folder / "Database" / "link").symlink_to(self.source)
        with self.assertRaises(SystemExit):
            t.local_assets(folder)
        self.assertEqual(self.uploads, [])

    def test_new_fm24_tree_and_existing_fm27_games(self):
        for year, title in (("24", "Football Manager 2024"), ("27", "Football Manager 27")):
            folder = self.pad / t.SUPPORT / title / "games"
            if year == "27":
                folder.mkdir(parents=True)
                (folder / "career.fm").write_bytes(b"existing")
            with patch.object(sys, "argv", ["transfer.py", str(self.app), "--fm" + year, str(self.source)]):
                t.main()
                t.main()
            copies = list(folder.glob("Imported-FM" + year + "-*.fm"))
            self.assertEqual(len(copies), 2)
            self.assertTrue(all(f.read_bytes() == b"career" for f in copies))
        self.assertEqual((folder / "career.fm").read_bytes(), b"existing")
        self.assertEqual(self.source.read_bytes(), b"career")
        for secret in (self.bundle, "target", self.source.name, str(self.root)):
            self.assertNotIn(secret, self.output.getvalue())

    def test_save_collision_symlink_and_invalid_inputs(self):
        folder = self.pad / t.SUPPORT / t.GAMES["27"] / "games"
        folder.mkdir(parents=True)
        existing = folder / "imported-fm27-fixed.FM"
        existing.write_bytes(b"existing")
        with patch.object(t.secrets, "token_hex", return_value="fixed"), self.assertRaises(SystemExit):
            t.transfer_save([], self.source, "27")
        self.assertEqual(existing.read_bytes(), b"existing")
        (self.pad / t.SUPPORT / t.GAMES["24"]).symlink_to(folder.parent)
        with self.assertRaises(SystemExit):
            t.transfer_save([], self.source, "24")
        link = self.root / "link.fm"
        link.symlink_to(self.source)
        empty = self.root / "empty.fm"
        empty.touch()
        for source in (empty, link, self.app / "Info.plist", self.root / "missing.fm"):
            with self.assertRaises(SystemExit):
                t.transfer_save([], source, "27")
        self.assertEqual(self.uploads, [])

    def test_bad_readback_same_length(self):
        self.corrupt = True
        with self.assertRaisesRegex(SystemExit, "Verification failed"):
            t.transfer_save([], self.source, "24")
        self.assertEqual(self.source.read_bytes(), b"career")

    def test_destination_changes_during_staging(self):
        folder = self.pad / t.SUPPORT / t.GAMES["24"]
        def concurrent_copy(source, staged):
            staged.write_bytes(source.read_bytes())
            folder.mkdir()
        with patch.object(shutil, "copyfile", side_effect=concurrent_copy), self.assertRaises(SystemExit):
            t.transfer_save([], self.source, "24")
        self.assertEqual(self.uploads, [])

    def test_malformed_listing_is_not_an_empty_destination(self):
        with patch.object(t, "query", return_value={"files": {}}), self.assertRaises(SystemExit):
            t.transfer_assets([], self.make_assets())
        self.assertEqual(self.uploads, [])

    def save(self, group, rel, data=b"game"):
        dest = self.pad / t.SAVE_FOLDERS[group] / rel
        dest.parent.mkdir(parents=True, exist_ok=True)
        dest.write_bytes(data)
        return dest

    def test_backup_three_trees_repeat_and_private_output(self):
        saves = [("FM27", "career.fm"), ("FM24", "career.fm"), ("Removed", "a/old.fm"),
                 ("Removed", "b/old.fm"), ("FM27", "auto save 1.FM")]
        for i, (group, rel) in enumerate(saves):
            self.save(group, rel, bytes([i]))
        self.assertEqual(t.SAVE_FOLDERS["Removed"], "Library/Application Support/FM27 Removed Saves")
        with patch.object(sys, "argv", ["transfer.py", str(self.app), "--backup"]):
            t.main()
            t.main()
        self.assertEqual(self.sign.call_count, 2)
        backups = list(self.docs.glob("FM27-backup-*"))
        self.assertEqual(len(backups), 2)
        for backup in backups:
            self.assertEqual(backup.stat().st_mode & 0o777, 0o700)
            self.assertFalse((backup / "INCOMPLETE").exists())
            for i, (group, rel) in enumerate(saves):
                copy = backup / group / rel
                self.assertEqual(copy.read_bytes(), bytes([i]))
                self.assertEqual(copy.stat().st_mode & 0o777, 0o600)
                self.assertEqual((self.pad / t.SAVE_FOLDERS[group] / rel).read_bytes(), bytes([i]))
                self.assertNotIn(rel, self.output.getvalue())
            self.assertNotIn(backup.name, self.output.getvalue())
        for secret in (self.bundle, "target", str(self.root)):
            self.assertNotIn(secret, self.output.getvalue())
        self.assertEqual(self.uploads, [])

    def test_backup_empty_or_absent_folders(self):
        t.backup([])
        (self.pad / t.SAVE_FOLDERS["FM24"]).mkdir(parents=True)
        t.backup([])
        self.assertFalse(self.docs.exists())
        self.save("Removed", "group/old.fm")
        t.backup([])
        self.assertEqual(len(list(self.docs.glob("*/Removed/group/old.fm"))), 1)
        self.assertEqual(self.uploads, [])

    def test_backup_interruption_preserves_previous_and_partial_copies(self):
        original = self.save("FM27", "one.fm")
        t.backup([])
        previous = next(self.docs.iterdir())
        second = self.save("FM24", "two.fm")
        def interrupt(*args, **kwargs):
            if args[args.index("--source") + 1].endswith("two.fm"):
                raise subprocess.CalledProcessError(1, str(second))
            self.copy(*args, **kwargs)
        with patch.object(t, "call", side_effect=interrupt), self.assertRaises(SystemExit) as error:
            t.backup([])
        self.assertNotIn(str(second), str(error.exception))
        partial = next(self.docs.glob("*/INCOMPLETE")).parent
        self.assertNotEqual(partial, previous)
        for folder in (previous, partial):
            self.assertEqual((folder / "FM27/one.fm").read_bytes(), b"game")
        self.assertEqual(original.read_bytes(), second.read_bytes())
        self.assertEqual(self.uploads, [])

    def test_backup_detects_changed_remote_or_truncated_local(self):
        original = self.save("FM27", "one.fm")
        def change(*args, **kwargs):
            self.copy(*args, **kwargs)
            original.rename(original.with_name("renamed.fm"))
        with patch.object(t, "call", side_effect=change), self.assertRaises(SystemExit):
            t.backup([])
        self.corrupt = True
        with self.assertRaises(SystemExit):
            t.backup([])
        self.assertEqual(len(list(self.docs.glob("*/INCOMPLETE"))), 2)
        self.assertEqual(self.uploads, [])

    def test_backup_rejects_link_traversal_and_project_destination(self):
        self.save("FM27", "one.fm")
        with patch.object(t, "__file__", str(self.docs / "transfer.py")), self.assertRaises(SystemExit):
            t.backup([])
        (self.pad / t.SAVE_FOLDERS["FM27"] / "link").symlink_to(self.source)
        with self.assertRaises(SystemExit):
            t.backup([])
        bad = {"relativePath": "../other", "resources": {"isDirectory": False, "isSymbolicLink": False},
               "metadata": {"size": 1}}
        with patch.object(t, "query", return_value={"files": [bad]}), self.assertRaises(SystemExit):
            t.backup([])
        self.assertFalse(self.docs.exists())
        self.assertEqual(self.uploads, [])


if __name__ == "__main__":
    unittest.main()
