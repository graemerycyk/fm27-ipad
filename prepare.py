"""Use the signing inputs of a dedicated development build, without changing it."""
import datetime
import hashlib
import plistlib
from pathlib import Path
import re
import subprocess
import sys
import tempfile


def require(ok, message):
    if not ok:
        raise SystemExit(message)


def output(*args):
    return subprocess.check_output(args, stderr=subprocess.DEVNULL)


def prepare(app, lab):
    embedded = app / "embedded.mobileprovision"
    require(embedded.is_file() and (app / "Info.plist").is_file(),
            "Supply an Xcode Debug-iphoneos .app with an embedded profile.")
    info = plistlib.loads((app / "Info.plist").read_bytes())
    bundle_id = info["CFBundleIdentifier"]
    require("iPhoneOS" in info.get("CFBundleSupportedPlatforms", []),
            "Build for a physical device in Xcode.")
    output("/usr/bin/codesign", "--verify", "--strict", str(app))
    profile = plistlib.loads(output("/usr/bin/security", "cms", "-D", "-i", str(embedded)))
    entitlements = plistlib.loads(output("/usr/bin/codesign", "-d", "--entitlements", ":-", str(app)))
    allowed = profile["Entitlements"]
    require(profile.get("ProvisionedDevices") and allowed.get("get-task-allow")
            and entitlements.get("get-task-allow"), "Use a development-signed build.")
    expiry = profile["ExpirationDate"].replace(tzinfo=datetime.timezone.utc)
    require(expiry > datetime.datetime.now(datetime.timezone.utc),
            "The development profile has expired. Build again in Xcode.")
    app_id = entitlements.get("application-identifier", "")
    permitted = allowed.get("application-identifier", "")
    team = entitlements.get("com.apple.developer.team-identifier")
    require(team and team in profile.get("TeamIdentifier", [])
            and app_id.partition(".")[2] == bundle_id
            and (permitted == app_id or (permitted.endswith("*") and app_id.startswith(permitted[:-1]))),
            "The app's signing team, profile and bundle identifier must match.")
    with tempfile.TemporaryDirectory(dir=lab) as folder:
        prefix = Path(folder) / "cert"
        output("/usr/bin/codesign", "-d", f"--extract-certificates={prefix}", str(app))
        certificate = (Path(folder) / "cert0").read_bytes()
    require(certificate in profile["DeveloperCertificates"],
            "The signing certificate is missing from this profile.")
    # macOS identifies a signing identity by its certificate's SHA-1 fingerprint.
    fingerprint = hashlib.sha1(certificate).hexdigest().upper()
    identities = output("/usr/bin/security", "find-identity", "-v", "-p", "codesigning").decode()
    require(fingerprint in re.findall(r"\b[0-9A-F]{40}\b", identities.upper()),
            "Select a valid Apple Development identity in Xcode on this Mac.")
    (lab / "identity").write_text(fingerprint, encoding="ascii")
    (lab / "profile").write_bytes(embedded.read_bytes())
    (lab / "lab.plist").write_bytes(plistlib.dumps(entitlements))


if __name__ == "__main__":
    try:
        prepare(Path(sys.argv[1]), Path(sys.argv[2]))
    except (OSError, KeyError, ValueError, subprocess.SubprocessError, plistlib.InvalidFileException):
        raise SystemExit("Check your Xcode device build, its profile and the local signing identity.")
