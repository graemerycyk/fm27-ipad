from pathlib import Path
import plistlib
import sys
import tempfile
import unittest

sys.path.insert(0, str(Path(__file__).resolve().parents[1] / "tools"))
import local_launch as launch


class LaunchTest(unittest.TestCase):
    def setUp(self):
        sandbox = tempfile.TemporaryDirectory()
        self.addCleanup(sandbox.cleanup)
        top = Path(sandbox.name)
        self.root = top / "common" / launch.TITLE
        self.root.mkdir(parents=True)
        self.manifest = top / f"appmanifest_{launch.APPID}.acf"
        self.manifest.write_text(f'"appid" "{launch.APPID}"\n"name" "{launch.TITLE}"\n'
                                 f'"installdir" "{launch.TITLE}"\n"other" "unrelated"\n')
        self.work = top / "test"
        self.app = self.work / "FM27.app"
        self.app.mkdir(parents=True)
        self.info = self.app / "Info.plist"
        self.info.write_bytes(plistlib.dumps(dict(CFBundleIdentifier="test.fm27dev",
                                                 CFBundleExecutable="FM27", SHIMBlockNetwork=True)))
        self.ent = self.work / "lab.plist"
        self.ent.write_bytes(plistlib.dumps({"get-task-allow": True,
                                            "application-identifier": "TEST.test.fm27dev"}))
        self.output = self.app / "steam_appid.txt"

    def test_stage_only_release_number(self):
        launch.stage(self.root, self.work)
        self.assertEqual(self.output.read_bytes(), launch.APPID.encode("ascii"))
        with self.assertRaises(FileExistsError):
            launch.stage(self.root, self.work)

    def test_wrong_identifier(self):
        self.manifest.write_text(self.manifest.read_text().replace(launch.APPID, "0"))
        self.rejected()

    def test_duplicate(self):
        self.manifest.write_text(self.manifest.read_text() * 2)
        self.rejected()

    def test_store_profile(self):
        self.ent.write_bytes(plistlib.dumps({"get-task-allow": False}))
        self.rejected()

    def test_other_application(self):
        self.info.write_bytes(plistlib.dumps(dict(CFBundleIdentifier="test.another")))
        self.rejected()

    def rejected(self):
        with self.assertRaises(ValueError):
            launch.stage(self.root, self.work)
        self.assertFalse(self.output.exists())


if __name__ == "__main__":
    unittest.main()
