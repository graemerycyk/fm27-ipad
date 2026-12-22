"""Private, version-specific Mac-to-iPad staging for FM27. Never edit Steam files."""
import ctypes
import hashlib
import json
import os
from pathlib import Path
import plistlib
import shutil
import subprocess

VERSION = "27.2.1.2536568"
MAC_EXE = "Football Manager 27"
EXPECTED_ID = "com.SportsInteractive.FootballManager27"
PLUGIN = "PlugIns/game_plugin.bundle/Contents"
BUNDLES = {
    "game_plugin": "game_plugin",
    "BacktraceMacUnity": "BacktraceMacUnity",
    "GadsmeMacPlugin": "GadsmePlugin",
}
FRAMEWORKS = ("PlayFabPartyMac", "PlayFabMultiplayerFramework_macOS")
COMPONENTS = {
    "MacOS/" + MAC_EXE: "FM27",
    "Frameworks/UnityPlayer.dylib": "Frameworks/UnityPlayer.dylib",
    "Frameworks/GameAssembly.dylib": "Frameworks/GameAssembly.dylib",
    "PlugIns/lib_burst_generated.bundle": "Mac/Contents/PlugIns/lib_burst_generated.bundle",
}
for bundle, binary in BUNDLES.items():
    rel = f"PlugIns/{bundle}.bundle/Contents/MacOS/{binary}"
    COMPONENTS[rel] = f"Frameworks/{binary}.dylib"
for lib in ("libsteam_api.dylib", "libEOSSDK-Mac-Shipping.dylib"):
    COMPONENTS[f"{PLUGIN}/Frameworks/{lib}"] = "Frameworks/" + lib
for fw in FRAMEWORKS:
    COMPONENTS[f"{PLUGIN}/Frameworks/{fw}.framework/Versions/A/{fw}"] = f"Frameworks/{fw}.dylib"

def validate_metadata(root):
    p = root / "Info.plist"
    if not p.is_file():
        raise ValueError("The Steam Mac installation is incomplete.")
    info = plistlib.loads(p.read_bytes())
    if (info.get("CFBundleIdentifier") != EXPECTED_ID or
        info.get("CFBundleShortVersionString") != VERSION or
        info.get("CFBundleExecutable") != MAC_EXE or
        info.get("NSPrincipalClass") != "PlayerApplication"):
        raise ValueError("Unexpected FM27 Mac release. Review the component layout first.")
    return info

def fingerprint(path):
    h = hashlib.sha256()
    with path.open("rb") as f:
        for part in iter(lambda: f.read(1024 * 1024), b""):
            h.update(part)
    return h.hexdigest()

def inventory(root):
    validate_metadata(root)
    files = {}
    for name in COMPONENTS:
        p = root / name
        if p.is_symlink() or not p.is_file() or root not in p.resolve().parents:
            raise ValueError(f"Missing or invalid component: {name}")
        result = subprocess.run(["lipo", "-archs", str(p)], capture_output=True, text=True)
        if result.returncode or "arm64" not in result.stdout.split():
            raise ValueError(f"No readable native ARM64 slice: {name}")
        files[name] = fingerprint(p)
    return files

def clone_resource(src, dst):
    # APFS copy-on-write keeps a full private layout without a second 9 GB allocation.
    # No hard links. Each writable component must have its own inode.
    clone = ctypes.CDLL(None, use_errno=True).clonefile
    clone.argtypes = (ctypes.c_char_p, ctypes.c_char_p, ctypes.c_uint32)
    clone.restype = ctypes.c_int
    if clone(os.fsencode(src), os.fsencode(dst), 0) != 0:
        if shutil.disk_usage(Path(dst).parent).free < os.path.getsize(src) + 3 * 1024**3:
            raise OSError("Insufficient space for a private staging copy.")
        shutil.copyfile(src, dst)
    return dst

def stage(src, out, temp, check):
    src = Path(src).resolve(strict=True)
    out, temp = Path(out), Path(temp)
    if out.exists() or out.is_symlink() or src in out.resolve().parents:
        raise ValueError("Expected a new, separate app staging path.")
    info = validate_metadata(src)
    if inventory(src) != check:
        raise ValueError("Native component hashes differ from the inspected Steam release.")
    for path in (src/"Resources/Data/il2cpp_data/Metadata/global-metadata.dat",
                 src/"Resources/Data/globalgamemanagers",src/"Resources/Data/StreamingAssets",
                 src/PLUGIN/"Resources/shared/data"):
        if not path.exists():
            raise ValueError("FM27 data missing: " + path.name)
    for p in src.rglob("*"):
        if p.is_symlink() and (p.parts[-1] == "Contents" or src not in p.resolve(strict=True).parents):
            raise ValueError("Unexpected link outside the app or linked bundle contents.")
    out.mkdir(mode=0o700)
    mac = out / "Mac/Contents"
    mac.mkdir(parents=True)
    (mac/"MacOS").mkdir()
    for name, rel in COMPONENTS.items():
        target = out / rel
        target.parent.mkdir(parents=True,exist_ok=True)
        clone_resource(src/name, target)
        target.chmod(0o755)
    # Leave Unity's streaming assets and the game database in their native relative
    # locations so Foundation, C and Unity see exactly the same read-only resources.
    for sub in ["Resources"] + [f"PlugIns/{b}.bundle/Contents/Resources" for b in BUNDLES]:
        base = src/sub
        if not base.is_dir():
            continue
        if base.is_symlink() or any(p.is_symlink() for p in base.rglob("*")):
            raise ValueError("Unexpected symbolic link in game resources.")
        shutil.copytree(base, mac/sub, copy_function=clone_resource)
    for b,exe in BUNDLES.items():
        sub=f"PlugIns/{b}.bundle/Contents/Info.plist"
        bm = plistlib.loads((src/sub).read_bytes())
        if bm.get("CFBundleExecutable") != exe:
            raise ValueError(f"Incorrect bundle executable for {b}.")
        # Retain only the desktop resource bundle here. Its code is signed
        # independently in the iPad app's Frameworks directory.
        (mac/sub).parent.mkdir(parents=True,exist_ok=True)
        bm = {k:v for k,v in bm.items() if not k.startswith(("DT","LS","BuildMachine"))
              and k != "CFBundleExecutable"}
        bm.update(CFBundlePackageType="BNDL",CFBundleSupportedPlatforms=["iPhoneOS"],
                  MinimumOSVersion="17.0", CFBundleVersion="1", CFBundleShortVersionString="1.0")
        (mac/sub).write_bytes(plistlib.dumps(bm))
    (temp/"components.json").write_text(json.dumps(COMPONENTS, indent=2))
    return info, [str(out/rel) for rel in COMPONENTS.values()]

def local_dylib(dep):
    if not dep.startswith(("@rpath/", "@executable_path/", "@loader_path/")):
        return None
    leaf = dep.rsplit("/",1)[-1]
    if leaf in FRAMEWORKS:
        leaf += ".dylib"
    return "@rpath/" + leaf if "Frameworks/" + leaf in COMPONENTS.values() else None
