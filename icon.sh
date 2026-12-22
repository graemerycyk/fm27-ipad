#!/bin/bash
# Compile the original Mac application's supplied icon for the iPad.
set -euo pipefail
out=$1
game=$2
app="$out/FM27.app"
icon="$out/AppIcon.icon"
if [[ ! -s "$game/Contents/Resources/PlayerIcon.icns" ]]; then
    echo 'The installed Mac release has no PlayerIcon.icns. Leaving the system development icon.'
    exit 0
fi
mkdir -p "$icon/Assets"
iconutil --convert iconset -o "$out/Art.iconset" "$game/Contents/Resources/PlayerIcon.icns"
cp "$out/Art.iconset/icon_512x512@2x.png" "$icon/Assets/FM27.png"
cp icon.json "$icon/icon.json"
xcrun actool "$icon" --compile "$app" --app-icon AppIcon --output-partial-info-plist "$out/icon.plist" --platform iphoneos --target-device ipad --minimum-deployment-target 17.0 --output-format human-readable-text --warnings --errors
/usr/bin/python3 -I - "$app/Info.plist" "$out/icon.plist" <<'PY'
from pathlib import Path
import sys,plistlib
p=Path(sys.argv[1])
config=plistlib.loads(p.read_bytes())
assets=plistlib.loads(Path(sys.argv[2]).read_bytes())
assert "CFBundleIcons~ipad" in assets or "CFBundleIcons" in assets
config.update(assets,CFBundleName="FM27",CFBundleDisplayName="FM27")
p.write_bytes(plistlib.dumps(config))
PY
