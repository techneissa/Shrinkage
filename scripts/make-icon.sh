#!/usr/bin/env bash
# Generate the macOS app icon set from one square PNG (1024x1024 recommended).
# Usage: scripts/make-icon.sh path/to/icon.png
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
SRC="${1:-}"
DEST="$ROOT/Sources/Shrinkage/Assets.xcassets/AppIcon.appiconset"

if [[ -z "$SRC" || ! -f "$SRC" ]]; then
    echo "usage: $0 path/to/icon.png" >&2
    exit 2
fi

mkdir -p "$DEST"
rm -f "$DEST"/icon_*.png

entries=()
for spec in 16:1 16:2 32:1 32:2 128:1 128:2 256:1 256:2 512:1 512:2; do
    size="${spec%%:*}"
    scale="${spec##*:}"
    pixels=$(( size * scale ))
    name="icon_${size}x${size}@${scale}x.png"
    sips -s format png -z "$pixels" "$pixels" "$SRC" --out "$DEST/$name" >/dev/null
    entries+=("    { \"idiom\" : \"mac\", \"scale\" : \"${scale}x\", \"size\" : \"${size}x${size}\", \"filename\" : \"$name\" }")
done

{
    echo '{'
    echo '  "images" : ['
    (IFS=$',\n'; printf '%s,\n' "${entries[@]}" | sed '$ s/,$//')
    echo '  ],'
    echo '  "info" : { "author" : "xcode", "version" : 1 }'
    echo '}'
} > "$DEST/Contents.json"

echo "Wrote ${#entries[@]} icon sizes to $DEST"
