"""Check one connected iPad and optionally install the private FM27 build."""
import argparse
import datetime
import json
from pathlib import Path
import plistlib
import subprocess
import sys

sys.path.insert(0, str(Path(__file__).resolve().parent / "tools"))
import layout
import split_assets


def check(ok, reason):
    if not ok:
        raise ValueError(reason)


def select_device(devices, allowed, product=None):
    wired = []
    for device in devices:
        props = device["hardwareProperties"]
        conn = device["connectionProperties"]
        if props.get("deviceType") != "iPad" or conn.get("transportType") != "wired":
            continue
        if product and product != props.get("productType"):
            continue
        wired.append(device)
    check(wired, "Connect and unlock the target iPad over USB, then try again.")
    check(len(wired) == 1, "Connect only the intended iPad.")
    check(wired[0]["hardwareProperties"].get("udid") in allowed,
          "The iPad is missing from the development profile. Rebuild for it in Xcode.")
    return wired[0]["identifier"]


def check_package(app):
    info = plistlib.loads((app / "Info.plist").read_bytes())
    bid = info["CFBundleIdentifier"]
    check(bid.endswith(".fm27dev") and info.get("CFBundleExecutable") == "FM27"
          and info.get("UIDeviceFamily") == [2]
          and info["CFBundleShortVersionString"] + "." + info["CFBundleVersion"] == layout.VERSION,
          "Select a completed, dedicated FM27 device build.")
    for rel in layout.COMPONENTS.values():
        check((app / rel).is_file(), "Missing FM27 component.")
    metadata = app / "Mac/Contents/Resources/Data/il2cpp_data/Metadata/global-metadata.dat"
    check(metadata.is_file() and metadata.stat().st_size > 1024**2, "Missing FM27 Unity data.")
    data = app / "Mac/Contents" / layout.PLUGIN / "Resources/shared/data"
    check(data.is_dir() and any(data.iterdir()), "Missing FM27 database.")
    if info.get("SHIMPathRedirects"):
        check(info["SHIMPathRedirects"] == split_assets.REDIRECTS
              and info.get("SHIMAssetVersion") == layout.VERSION, "Unexpected FM27 asset locations.")
    profile = plistlib.loads(subprocess.check_output(
        ["security", "cms", "-D", "-i", str(app / "embedded.mobileprovision")], stderr=subprocess.DEVNULL))
    expiry = profile["ExpirationDate"].replace(tzinfo=datetime.timezone.utc)
    check(expiry > datetime.datetime.now(datetime.timezone.utc)
          and profile["Entitlements"].get("get-task-allow"), "New development signing required.")
    return profile["ProvisionedDevices"]


def query(*args):
    output = subprocess.check_output(["xcrun", "devicectl", *args, "--timeout", "30",
                                      "--quiet", "--json-output", "-"], stderr=subprocess.DEVNULL, timeout=50)
    return json.loads(output)["result"]


def require_idle(target, read):
    if read("device", "info", "lockState", "--device", target)["passcodeRequired"] is not False:
        sys.exit("Unlock the iPad and keep it awake.")
    running = read("device", "info", "processes", "--device", target)["runningProcesses"]
    if not isinstance(running, list) or any("/FM27.app/FM27" in str(p) for p in running):
        sys.exit("Quit FM27 on the iPad first.")


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("app", type=Path)
    parser.add_argument("--product", help="Limit the target to a specific model, e.g. iPad8,10")
    parser.add_argument("--install", action="store_true", help="Install after the checks pass")
    args = parser.parse_args()
    app = args.app.resolve(strict=True)
    allowed = check_package(app)
    target = select_device(query("list", "devices")["devices"], allowed, args.product)
    subprocess.run(["codesign", "--verify", "--deep", "--strict", str(app)], check=True,
                   stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL)
    print("Verified the FM27 signature and the connected iPad's profile coverage.", flush=True)
    if args.install:
        require_idle(target, query)
        subprocess.run(["xcrun", "devicectl", "device", "install", "app", "--device", target,
                        "--timeout", "1800", "--quiet", str(app)], check=True,
                       stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL)
        print("Installed FM27. Verify the game assets before launching.")


if __name__ == "__main__":
    try:
        main()
    except ValueError as exc:
        sys.exit(str(exc) if type(exc) is ValueError else "Unexpected device or profile data.")
    except (OSError, TypeError, KeyError, plistlib.InvalidFileException, subprocess.SubprocessError):
        sys.exit("Check the FM27 path, Xcode signing, USB connection and free space on the unlocked iPad.")
