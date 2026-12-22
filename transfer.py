"""Transfer FM27 assets, import a career or back up saves over USB. Quit FM27 first."""
import argparse
import datetime
import filecmp
import json
from pathlib import Path
import plistlib
import secrets
import shutil
import subprocess
import sys
import tempfile

sys.path.insert(0, str(Path(__file__).resolve().parent))
import device

ASSETS = "Documents/FM27Assets"
SUPPORT = "Library/Application Support/Sports Interactive"
GAMES = {"24": "Football Manager 2024", "27": "Football Manager 27"}
SAVE_FOLDERS = {
    "FM27": SUPPORT + "/" + GAMES["27"] + "/games",
    "FM24": SUPPORT + "/" + GAMES["24"] + "/games",
    "Removed": "Library/Application Support/FM27 Removed Saves",
}
TRANSFER_ERRORS = (OSError, KeyError, ValueError, TypeError, AttributeError, RuntimeError,
                   plistlib.InvalidFileException, subprocess.SubprocessError)


def require(ok, reason):
    if not ok:
        raise SystemExit(reason)


def call(*args, timeout=60):
    return subprocess.check_output(
        ["xcrun", "devicectl", *args, "--quiet", "--timeout", str(timeout), "--json-output", "-"],
        stderr=subprocess.DEVNULL, timeout=timeout + 20)


def query(*args):
    return json.loads(call(*args))["result"]


def destination(app, product):
    try:
        subprocess.run(["codesign", "--verify", "--deep", "--strict", str(app)],
                       check=True, stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL)
        allowed = device.check_package(app)
    except (ValueError, subprocess.SubprocessError):
        sys.exit("Check the FM27 build, development profile and signature.")
    config = plistlib.loads((app / "Info.plist").read_bytes())
    require(config.get("SHIMPathRedirects") == device.split_assets.REDIRECTS and
            config.get("SHIMAssetVersion") == device.layout.VERSION,
            "Use the FM27 build with separate assets.")
    bid = config["CFBundleIdentifier"]
    try:
        target = device.select_device(query("list", "devices")["devices"], allowed, product)
    except ValueError:
        sys.exit("Connect one unlocked iPad covered by this development profile over USB.")
    apps = query("device", "info", "apps", "--device", target)["apps"]
    version, build = config["CFBundleShortVersionString"], config["CFBundleVersion"]
    require(any(a.get("name") == "FM27" and a.get("bundleIdentifier") == bid and
                a.get("version", version) == version and a.get("bundleVersion", build) == build
                for a in apps), "Install this signed FM27 build on the iPad first.")
    device.require_idle(target, query)
    return ["--device", target, "--domain-type", "appDataContainer", "--domain-identifier", bid]


def files(domain, parent, recursive=False):
    items = query("device", "info", "files", *domain, "--subdirectory", parent,
                  "--recurse" if recursive else "--no-recurse")["files"]
    require(isinstance(items, list), "Could not verify the iPad folder contents.")
    found = {}
    for item in items:
        rel, attrs = item["relativePath"], item["resources"]
        path = Path(rel)
        require(attrs["isSymbolicLink"] is False and not path.is_absolute() and "\0" not in rel and
                ".." not in path.parts and (recursive or len(path.parts) <= 1)
                and str(path) not in found, "Unexpected path in the iPad folder.")
        if attrs["isDirectory"] is True:
            found[str(path)] = None
        else:
            size = item["metadata"]["size"]
            require(path.parts and attrs["isDirectory"] is False and type(size) is int and size >= 0,
                    "Unexpected file entry on the iPad.")
            found[str(path)] = size
    return found


def has_folder(contents, name):
    matches = [n for n in contents if n.casefold() == name.casefold()]
    require(not matches or (matches == [name] and contents[name] is None),
            "An unexpected item already occupies the destination. Nothing was replaced.")
    return bool(matches)


def exists(domain, parent, name):
    return has_folder(files(domain, parent), name)


def save_inventory(domain):
    # Check each parent first. An error reading a directory must never mean it was empty.
    parents, sizes = {}, {}
    for label, root in SAVE_FOLDERS.items():
        parent = "Library"
        for name in Path(root).parts[1:]:
            if parent not in parents:
                parents[parent] = files(domain, parent)
            if not has_folder(parents[parent], name):
                break
            parent += "/" + name
        else:
            for rel, size in files(domain, root, recursive=True).items():
                if size is not None:
                    sizes[Path(label, rel)] = size
    return sizes


def backup(domain):
    before = save_inventory(domain)
    if not before:
        require(not save_inventory(domain), "The save list changed. Run the backup again.")
        print("No save files found. No backup created.")
        return

    docs = (Path.home() / "Documents").resolve()
    require(Path(__file__).resolve().parent not in (docs, *docs.parents),
            "Keep the backup destination outside the source folder.")
    docs.mkdir(exist_ok=True)
    # mkdtemp creates a fresh 0700 directory. Keep even an interrupted copy for recovery.
    prefix = datetime.datetime.now().strftime("FM27-backup-%Y%m%d-%H%M%S-")
    folder = Path(tempfile.mkdtemp(prefix=prefix, dir=str(docs)))
    incomplete = folder / "INCOMPLETE"
    incomplete.touch(mode=0o600, exist_ok=False)
    try:
        for rel, size in before.items():
            target = folder / rel
            target.parent.mkdir(mode=0o700, parents=True, exist_ok=True)
            require(not target.is_symlink() and not target.exists(), "Backup name conflict.")
            remote = Path(SAVE_FOLDERS[rel.parts[0]]).joinpath(*rel.parts[1:])
            call("device", "copy", "from", *domain, "--source", str(remote),
                 "--destination", str(target), timeout=360)
            require(not target.is_symlink() and target.is_file() and target.stat().st_size == size,
                    "Unexpected backup copy.")
            target.chmod(0o600)
        local = {}
        for path in folder.rglob("*"):
            require(not path.is_symlink(), "Unexpected link in backup.")
            if path != incomplete and not path.is_dir():
                local[path.relative_to(folder)] = path.stat().st_size
        after = save_inventory(domain)
        require(before == local == after, "The save list or file sizes changed.")
        incomplete.unlink()
    except (*TRANSFER_ERRORS, SystemExit, KeyboardInterrupt):
        sys.exit("Backup incomplete. Partial copies remain in Documents. Keep the iPad originals and retry.")
    print(f"Verified names and sizes for {len(before)} files in a new private backup in Documents.")


def local_assets(folder):
    manifest = folder.parent / "asset-sizes.json"
    require((folder / "Database").is_dir() and (folder / "StreamingAssets").is_dir()
            and not folder.is_symlink() and manifest.is_file() and
            not manifest.is_symlink(), "Keep the assets and size manifest beside FM27.app.")
    sizes = {}
    for path in folder.rglob("*"):
        rel = path.relative_to(folder)
        require(not path.is_symlink() and (rel.parts[0] in ("StreamingAssets", "Database")
                or str(rel) == "version.txt") and path.suffix.lower() != ".fm",
                "Unexpected item in the Mac asset folder.")
        if not path.is_dir():
            require(path.is_file(), "Invalid item in the Mac asset folder.")
            sizes[str(rel)] = path.stat().st_size
    require({Path(k).parts[0] for k in sizes} == {"StreamingAssets", "Database", "version.txt"}
            and sizes == json.loads(manifest.read_bytes())
            and (folder / "version.txt").read_text().strip() == device.layout.VERSION,
            "The Mac assets do not match this build. Rebuild the assets first.")
    return sizes


def transfer_assets(domain, folder):
    sizes = local_assets(folder)
    present = exists(domain, "Documents", "FM27Assets")
    if not present:
        print("Copying FM27 assets. Keep the iPad unlocked and FM27 closed.", flush=True)
        call("device", "copy", "to", *domain, "--source", str(folder),
             "--destination", ASSETS, timeout=1800)
    actual = files(domain, ASSETS, recursive=True)
    require({k: v for k, v in actual.items() if v is not None} == sizes,
            "The iPad assets are incomplete or different. Existing files will not be replaced.")
    with tempfile.TemporaryDirectory() as temp:
        version = Path(temp) / "version.txt"
        call("device", "copy", "from", *domain, "--source", ASSETS + "/version.txt",
             "--destination", str(version))
        require(version.read_bytes() == (folder / "version.txt").read_bytes(),
                "The iPad asset version differs. Existing files will not be replaced.")
    print("Verified asset paths, sizes and version." +
          (" Already present, no upload needed." if present else ""))


def transfer_save(domain, source, year):
    require(not source.is_symlink() and source.is_file() and source.suffix.lower() == ".fm"
            and source.stat().st_size > 0, "Choose a nonempty, regular .fm file.")
    # Stage only missing directories. Sending an existing games folder would risk a merge.
    name = "Imported-FM" + year + "-" + secrets.token_hex(8) + ".fm"
    parts = [GAMES[year], "games", name]
    parent = SUPPORT
    for index, part in enumerate(parts):
        if not exists(domain, parent, part):
            break
        require(part != name, "That import name is already in use. Please retry.")
        parent += "/" + part
    with tempfile.TemporaryDirectory() as temp:
        new = Path(temp).joinpath(*parts[index:])
        new.parent.mkdir(parents=True, exist_ok=True)
        shutil.copyfile(source, new)
        require(not exists(domain, parent, part), "The destination changed during staging. Retry the import.")
        call("device", "copy", "to", *domain, "--source", str(Path(temp) / part),
             "--destination", parent + "/" + part, timeout=360)
        back = Path(temp) / "readback.fm"
        call("device", "copy", "from", *domain, "--source", SUPPORT + "/" + "/".join(parts),
             "--destination", str(back), timeout=360)
        require(filecmp.cmp(back, new, shallow=False) and filecmp.cmp(back, source, shallow=False),
                "Verification failed. Do not load this imported copy.")
    print("Verified a new copy. In Load Game, look for Imported-FM" + year + " in the FM" + year + " list.")


class Parser(argparse.ArgumentParser):
    def error(self, message):
        self.print_usage(sys.stderr)
        self.exit(2, "Check the arguments. Use --help for options.\n")


def main():
    parser = Parser(prog="transfer.py", description=__doc__, allow_abbrev=False)
    parser.add_argument("app", type=Path, help="Signed FM27.app from the build")
    parser.add_argument("--product", help="Optionally select an iPad model, e.g. iPad8,10")
    mode = parser.add_mutually_exclusive_group(required=True)
    mode.add_argument("--assets", action="store_true", help="Verify or transfer FM27Assets once")
    mode.add_argument("--backup", action="store_true", help="Copy active, original and removed saves to Documents")
    for year in GAMES:
        mode.add_argument("--fm" + year, type=Path, metavar="SAVE", help="Import a local FM" + year + " career")
    args = parser.parse_args()
    app = args.app.resolve(strict=True)
    domain = destination(app, args.product)
    if args.assets:
        transfer_assets(domain, app.parent / "FM27Assets")
    elif args.backup:
        backup(domain)
    elif args.fm24:
        transfer_save(domain, args.fm24, "24")
    else:
        transfer_save(domain, args.fm27, "27")


if __name__ == "__main__":
    try:
        main()
    except TRANSFER_ERRORS:
        sys.exit("Transfer failed. Check the build, USB connection and storage. Verify any partial copy before use.")
