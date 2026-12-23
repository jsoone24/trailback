#!/usr/bin/env bash
# Run after `tauri build` on Linux. linuxdeploy follows the libheif plugin's
# dependencies and copies libde265 (HEVC decoder, patent-encumbered) into the
# AppImage. It also copies the system libjbig (GPL-2+) that libtiff links to. Remove the
# decoder, put our own stub (jbig-stub.c) in place of libjbig, and pack the AppImage again.
# The old AppImage is replaced only after the new one exists, and the unpacked tree has no libde265;
# any failure stops with an error and leaves the old file where it was.
# Usage: appimage-strip-hevc.sh [bundle/appimage dir]
set -euo pipefail
dir="$(realpath "${1:-src-tauri/target/release/bundle/appimage}")"
app="$dir/Trailback.AppDir"
[ -d "$app" ] || { echo "no $app" >&2; exit 1; }
# Where tauri keeps linuxdeploy's AppImage plugin depends on the version: in the bundle folder or in its cache.
plugin=""
for c in "${LINUXDEPLOY_PLUGIN_APPIMAGE:-}" "$dir/tools/linuxdeploy-plugin-appimage.AppImage" "$HOME/.cache/tauri/linuxdeploy-plugin-appimage-x86_64" "$HOME/.cache/tauri/linuxdeploy-plugin-appimage.AppImage"; do
    [ -n "$c" ] && [ -x "$c" ] && { plugin="$(realpath "$c")"; break; }
done
[ -n "$plugin" ] || { echo "linuxdeploy-plugin-appimage not found (set LINUXDEPLOY_PLUGIN_APPIMAGE)" >&2; exit 1; }
old=$(ls "$dir"/*.AppImage 2>/dev/null | head -1 || true)
find "$app" -depth -name 'libde265*' -print -exec rm -rf {} +
if find "$app" -name 'libde265*' | grep -q .; then echo "libde265 still present" >&2; exit 1; fi
if [ -e "$app/usr/lib/libjbig.so.0" ]; then
    cp "$app/usr/lib/Trailback/lib/tesseract/libjbig.so.0" "$app/usr/lib/libjbig.so.0"
    rm -rf "$app/usr/share/doc/libjbig0"
fi
tmp=$(mktemp -d); trap 'rm -rf "$tmp"' EXIT
(cd "$tmp" && ARCH=x86_64 APPIMAGE_EXTRACT_AND_RUN=1 "$plugin" --appdir "$app") >"$tmp/log" 2>&1 \
  || { cat "$tmp/log" >&2; echo "repacking failed; the old AppImage is untouched" >&2; exit 1; }
new=$(ls "$tmp"/*.AppImage 2>/dev/null | head -1 || true)
[ -n "$new" ] && [ -s "$new" ] || { cat "$tmp/log" >&2; echo "no new AppImage was written" >&2; exit 1; }
out=${old:-$new}
mv -f "$new" "$out"
[ -s "$out" ] || { echo "AppImage missing after repack" >&2; exit 1; }
echo "repacked $out"
