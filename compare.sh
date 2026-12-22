#!/bin/bash
# Usage: bash compare.sh BUILD_DIRECTORY "/path/to/fm.app"
set -euo pipefail
exec /usr/bin/python3 -I -B "$(dirname "$0")/compare.py" "$@"
