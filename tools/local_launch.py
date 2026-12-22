"""Stage Valve's documented development launch metadata for this local build only."""
from pathlib import Path
import plistlib
import re
import sys

TITLE = "Football Manager 27"
APPID = "4530370"


def app_id(root):
    root = root.resolve(strict=True)
    if root.name != TITLE or root.parent.name != "common":
        raise ValueError("Expected the installed FM27 Steam directory.")
    manifest = root.parent.parent / f"appmanifest_{APPID}.acf"
    # Collect only fields used to check the product. No account values are copied.
    fields = {}
    for line in manifest.read_text(encoding="utf-8").splitlines():
        entry = re.fullmatch(r'\s*"(appid|name|installdir)"\s*"([^"]*)"\s*', line)
        if entry:
            key, value = entry.groups()
            if key in fields:
                raise ValueError("Ambiguous release metadata.")
            fields[key] = value
    if fields != {"appid": APPID, "name": TITLE, "installdir": root.name}:
        raise ValueError("FM27 manifest mismatch.")
    return fields["appid"]


def stage(root, work):
    value = app_id(root)
    app = work / "FM27.app"
    if app.is_symlink() or not (work / "lab.plist").is_file():
        raise ValueError("Expected private development staging.")
    settings = plistlib.loads((work / "lab.plist").read_bytes())
    info = plistlib.loads((app / "Info.plist").read_bytes())
    if (not settings.get("get-task-allow") or
            not info["CFBundleIdentifier"].endswith(".fm27dev") or
            not settings["application-identifier"].endswith("." + info["CFBundleIdentifier"]) or
            info["CFBundleExecutable"] != "FM27" or not info.get("SHIMBlockNetwork")):
        raise ValueError("Expected matching private FM27 development app.")
    with (app / "steam_appid.txt").open("x", encoding="ascii") as f:
        f.write(value)
    print("Checked the installed App ID for local development.")


if __name__ == "__main__":
    stage(Path(sys.argv[1]), Path(sys.argv[2]))
