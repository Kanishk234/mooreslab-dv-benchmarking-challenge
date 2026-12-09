#!/usr/bin/env bash
# Package one sample's entry/ into a fresh ZIP outside entry/.
#
#   common/package_entry.sh <sample-slug> [version]
#
# Output: <slug>/dist/<slug>-entry-<version>.zip  (dist/ is git-ignored)
# Excludes build products, logs, waveforms, and editor droppings.
set -euo pipefail
REPO="$(cd "$(dirname "$0")/.." && pwd)"
SLUG="${1:?sample slug, e.g. serial-data-receiver}"
VER="${2:-v1}"
ENTRY="$REPO/$SLUG/entry"
[[ -d "$ENTRY" ]] || { echo "no $ENTRY"; exit 1; }
OUT_DIR="$REPO/$SLUG/dist"; mkdir -p "$OUT_DIR"
ZIP="$OUT_DIR/$SLUG-entry-$VER.zip"
rm -f "$ZIP"
( cd "$ENTRY" && zip -q -r -X "$ZIP" . \
    -x 'build/*' -x '*/build/*' -x 'obj_dir/*' -x '*.log' -x '*.vcd' -x '*.fst' -x '*.dat' \
    -x '*.zip' -x '*~' -x '.*.swp' -x '__pycache__/*' -x '*/__pycache__/*' -x '*.pyc' )
unzip -tq "$ZIP"
echo "--- listing"
unzip -l "$ZIP"
BYTES=$(stat -c %s "$ZIP")
FILES=$(unzip -Z1 "$ZIP" | grep -vc '/$')
UNPACKED=$(unzip -l "$ZIP" | tail -1 | awk '{print $1}')
if unzip -Z1 "$ZIP" | grep -qE '(^|/)build/|\.log$|\.vcd$|\.fst$'; then echo "ERROR: build products in archive"; exit 1; fi
echo "--- $ZIP : $BYTES bytes compressed, $UNPACKED bytes unpacked, $FILES files"
