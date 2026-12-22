"""Move only the two large data directories out of a private staging build."""
from pathlib import Path
import json
import plistlib
import sys

sys.path.insert(0, str(Path(__file__).resolve().parent))
import layout

PATHS = {
    "Contents/Resources/Data/StreamingAssets": "StreamingAssets",
    "game_plugin.bundle/Contents/Resources/shared/data": "Database",
}
REDIRECTS = {"/" + key: "Documents/FM27Assets/" + name for key, name in PATHS.items()}


def split(work, assets):
    app = work / "FM27.app"
    info = app / "Info.plist"
    config = plistlib.loads(info.read_bytes())
    if (not config["CFBundleIdentifier"].endswith(".fm27dev") or
            config.get("SHIMPathRedirects") or config["CFBundleExecutable"] != "FM27"
            or not (work / "lab.plist").is_file()):
        sys.exit("Requires a fresh FM27 staging build.")
    assets.mkdir(mode=0o700)
    for key, name in PATHS.items():
        base = app / ("Mac" if key.startswith("Contents/") else "Mac/Contents/PlugIns")
        source = base / key
        if not source.is_dir() or source.is_symlink() or app not in source.resolve().parents:
            sys.exit("Invalid resource directory.")
        source.rename(assets / name)
        source.mkdir()
        (source / ".asset-location").write_text(REDIRECTS["/" + key] + "\n")
    config.update(SHIMPathRedirects=REDIRECTS, SHIMAssetVersion=layout.VERSION)
    info.write_bytes(plistlib.dumps(config))
    (assets / "version.txt").write_text(layout.VERSION + "\n")
    sizes = {str(p.relative_to(assets)):p.stat().st_size for p in assets.rglob("*") if p.is_file()}
    (work / "asset-sizes.json").write_text(json.dumps(sizes, sort_keys=True))
    print(f"Separated {len(sizes)} resource files, {sum(sizes.values())} bytes.")


if __name__ == "__main__":
    split(Path(sys.argv[1]).resolve(strict=True), Path(sys.argv[2]))
