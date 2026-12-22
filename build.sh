#!/bin/bash
# Build only from an installed Mac copy and a matching, dedicated device profile.
set -euo pipefail
umask 077
if [[ $# != 1 || ! -d "$1" || "$1" != *.app ]]; then
    echo 'Usage: bash build.sh "/path/to/Debug-iphoneos/Development.app"' >&2
    exit 2
fi
development=$1
[[ "$development" == /* ]] || development="$PWD/$development"
game_root=${FM27_HOME:-"$HOME/Library/Application Support/Steam/steamapps/common/Football Manager 27"}
[[ "$game_root" == /* ]] || game_root="$PWD/$game_root"
game="$game_root/fm.app"
cd "$(dirname "$0")"
if [[ $(uname -m) != arm64 ]] || ! xcrun --sdk iphoneos --show-sdk-path >/dev/null; then
    echo 'Use an Apple silicon Mac with full Xcode and the iOS SDK.' >&2
    exit 2
fi
if [[ ! -f "$game/Contents/MacOS/Football Manager 27" || ! -f "$game/Contents/Info.plist" || ! -f release.json ]]; then
    echo 'Unsupported game executable or incomplete installation. Check the Steam Mac release and the inspected release inventory.' >&2
    exit 2
fi
bid=$(plutil -extract CFBundleIdentifier raw "$development/Info.plist")
if [[ "$bid" != *.fm27dev ]]; then
    echo 'Use a dedicated development app with its own identifier ending in .fm27dev to keep the original career app separate.' >&2
    exit 2
fi
private=$(mktemp -d /private/tmp/FM27Stage.XXXXXXXX)
dest="$private/work"
mkdir "$dest"
echo "Private staging directory: $private"
trap 'rm -rf -- "$dest"; rmdir "$private" 2>/dev/null || true' EXIT
export CLANG_MODULE_CACHE_PATH="$dest/Cache"
/usr/bin/python3 -I -B prepare.py "$development" "$dest"
TEAM=$(plutil -extract 'com\.apple\.developer\.team-identifier' raw "$dest/lab.plist")
IDENTITY=$(cat "$dest/identity")
test -n "$TEAM" && test -n "$IDENTITY" && test -n "$bid" || exit 1
export TEAM IDENTITY
/usr/bin/python3 -I -B -u tools/convert_app.py "$game" "$dest/FM27.app" "$bid" --profile "$dest/profile" --inventory release.json
bash icon.sh "$dest" "$game"
/usr/bin/python3 -I -B tools/split_assets.py "$dest" "$dest/FM27Assets"
/usr/bin/python3 -I -B tools/local_launch.py "$game_root" "$dest"
xcrun --sdk macosx clang -O2 -fobjc-arc -framework Metal -framework Foundation tools/mac_sky.m -o "$dest/mac_sky"
xcrun --sdk macosx clang -O2 -fobjc-arc -framework Metal -framework Foundation tools/mac_backdrop.m -o "$dest/mac_backdrop"
/usr/bin/python3 -I -B tools/match_art.py "$dest"
/usr/bin/python3 -I -B tools/graphics_catalog.py "$dest"
bash flatten.sh "$dest"
bash compare.sh "$dest" "$game"
/usr/bin/python3 -I -B tools/verify_layout.py "$dest/FM27.app" "$bid"
if [[ -d "$dest/FM27Assets" ]]; then
    mv "$dest/FM27Assets" "$dest/asset-sizes.json" "$private/"
    echo "Transfer the matching data folder once: $private/FM27Assets"
fi
mv "$dest/FM27.app" "$private/FM27.app"
printf 'Verified private device build at %s/FM27.app\n' "$private"
