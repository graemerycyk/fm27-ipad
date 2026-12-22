#!/bin/bash
# Non-device tests. Only synthetic inputs and the installed Xcode SDKs are used.
set -euo pipefail
umask 077
cd "$(dirname "$0")"
tmp=$(mktemp -d /private/tmp/fm27-check.XXXXXXXX)
trap 'rm -rf -- "$tmp"' EXIT
export CLANG_MODULE_CACHE_PATH="$tmp/Cache"
xcrun --sdk macosx clang -O1 -Wall -Wextra -Werror -Ishim/overrides tests/test_texture_budget.c -o "$tmp/budget"
"$tmp/budget"
xcrun --sdk macosx clang -O1 -Wall -Wextra -Werror -Ishim/overrides tests/test_volume.c -o "$tmp/volume"
"$tmp/volume"

xcrun --sdk macosx clang -O1 -Wall -Werror -Ishim/overrides tests/test_assets.c -o "$tmp/paths"
"$tmp/paths"
xcrun --sdk macosx clang -std=c11 -O2 -Wall -Wextra -Werror -Ishim/overrides tests/test_scroll.c -o "$tmp/scroll"
"$tmp/scroll"
xcrun --sdk macosx clang -O1 -fobjc-arc -DFM_COMPUTER_NAME_TEST -framework Foundation \
    shim/overrides/SystemConfiguration.m -o "$tmp/computer-name"
"$tmp/computer-name"

xcrun --sdk macosx clang -Ishim/overrides -O1 -Wall -Wextra -Werror -fobjc-arc -fno-modules -framework Foundation -framework Metal tests/test_buffers.m -o "$tmp/buffers"
"$tmp/buffers"
for file in ./*.sh; do bash -n "$file"; done
plutil -lint shim/Info-ios.plist shim/entitlements.plist
/usr/bin/python3 -I -B tests/test_mip_chain.py
/usr/bin/python3 -I -B tests/test_graphics_catalog.py
xcrun --sdk macosx clang -std=c11 -Wall -Wextra -Werror -Ishim/overrides tests/test_match_art.c -o "$tmp/art"
"$tmp/art"
/usr/bin/python3 -I -B tests/test_tools.py
/usr/bin/python3 -I -B tests/test_compare.py
/usr/bin/python3 -I -B tests/test_local_launch.py
/usr/bin/python3 -I -B tests/test_transfer.py

xcrun --sdk macosx clang -Ishim/overrides -O2 -Wall -Wextra -Werror -std=c99 \
    tests/test_bc.c -o "$tmp/texture"
"$tmp/texture"
xcrun --sdk macosx clang -O1 -arch arm64 -mcpu=apple-m1 -DVECTOR_TEST \
    shim/overrides/AppKit_Vector.m -o "$tmp/vector"
"$tmp/vector"
xcrun --sdk macosx clang -O1 -arch arm64 -mcpu=apple-a12 -Wall -Wextra -Werror -Ishim/overrides -DA12_FALLBACK -c tests/test_dot.c -o "$tmp/dot-fallback.o"
xcrun --sdk macosx clang -O1 -arch arm64 -mcpu=apple-m1 -Wall -Wextra -Werror -Ishim/overrides tests/test_dot.c "$tmp/dot-fallback.o" -o "$tmp/dot"
"$tmp/dot"
xcrun --sdk macosx clang -O1 -fobjc-arc -framework Foundation tests/test_keyboard.m \
    shim/overrides/Carbon.m shim/overrides/CoreServices.m -o "$tmp/keys"
"$tmp/keys"
xcrun --sdk macosx clang -O1 -Wall -Wextra -Werror -fobjc-arc -Ishim/overrides -framework Foundation tests/test_text_input.m -o "$tmp/interpret"
"$tmp/interpret"
xcrun --sdk macosx clang -O1 -Wall -Wextra -Werror -fobjc-arc -framework Foundation tests/test_save_recovery.m -o "$tmp/recovery"
"$tmp/recovery" "$tmp/synthetic"
xcrun --sdk macosx clang -O1 -fobjc-arc -framework Foundation tests/test_frames.m -o "$tmp/frames"
"$tmp/frames"
xcrun --sdk macosx clang -fobjc-arc -framework Foundation tools/macinfo.m -o "$tmp/macinfo"
xcrun --sdk iphoneos clang -target arm64-apple-ios17 -mcpu=apple-a12 \
    -fobjc-arc -O1 -fsyntax-only shim/overrides/*.m
if [[ "${1:-}" == "--metal" ]]; then
    xcrun --sdk macosx clang -Ishim/overrides -O2 -Wall -Wextra -Werror -fobjc-arc \
        -framework Foundation -framework Metal tests/test_metal.m -o "$tmp/metal"
    "$tmp/metal"
    xcrun --sdk macosx clang -O2 -Wall -Wextra -Werror -fobjc-arc -framework Metal -framework Foundation tools/mac_backdrop.m -o "$tmp/mac_backdrop"
    /usr/bin/python3 -I -B tests/test_backdrop.py "$tmp/mac_backdrop"
    xcrun --sdk macosx clang -O2 -Wall -Wextra -Werror -fobjc-arc -framework Metal -framework Foundation tools/mac_sky.m -o "$tmp/mac_sky"
    /usr/bin/python3 -I -B tests/test_sky.py "$tmp/mac_sky"
fi
echo "Source checks passed."
