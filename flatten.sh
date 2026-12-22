#!/bin/bash
# Final private signing and verification after the nested Unity bundles and icon.
set -euo pipefail
out=$1
app="$out/FM27.app"
identity=$(cat "$out/identity")
codesign -f --timestamp=none -s "$identity" --entitlements "$out/lab.plist" "$app"
codesign --verify --deep --strict "$app"
