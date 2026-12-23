#!/usr/bin/env bash
# Builds libheif 1.17.6 (LGPL 3.0, shared) and its libde265 plugin into src-tauri/binaries/heif-prefix.
# The Linux packages carry libheif and the plugin, so HEIC reads the same on every distribution (Ubuntu 22.04 ships
# libheif 1.12, too old for the core). The HEVC decoder itself, libde265, is NOT shipped (patent licensing): the plugin
# loads the distribution's own libde265.so.0 when the person has installed it. Needs cmake, a C++ compiler and the
# libde265 headers (libde265-dev).
# Sources are pinned by SHA-256 and cached in src-tauri/binaries/download-cache.
set -euo pipefail
here="$(cd "$(dirname "$0")/.." && pwd)"
bin="$here/src-tauri/binaries"
cache="$bin/download-cache"
prefix="$bin/heif-prefix"
mkdir -p "$cache"
if [ -e "$prefix/lib/libheif.so.1" ] && [ -e "$prefix/lib/libheif/libheif-libde265.so" ]; then echo "$prefix"; exit 0; fi

fetch() { # url sha256 file
    local url="$1" sum="$2" file="$cache/$3"
    if [ ! -f "$file" ] || ! echo "$sum  $file" | sha256sum -c --status; then
        curl -fL --retry 3 -o "$file.part" "$url"
        echo "$sum  $file.part" | sha256sum -c --quiet
        mv "$file.part" "$file"
    fi
}
fetch https://github.com/strukturag/libheif/releases/download/v1.17.6/libheif-1.17.6.tar.gz \
    8390baf4913eda0a183e132cec62b875fb2ef507ced5ddddc98dfd2f17780aee libheif-1.17.6.tar.gz

work="$(mktemp -d)"; trap 'rm -rf "$work"' EXIT
tar -xzf "$cache/libheif-1.17.6.tar.gz" -C "$work"
jobs="$(nproc)"
cmake -S "$work/libheif-1.17.6" -B "$work/heif" -DCMAKE_INSTALL_PREFIX="$prefix" \
    -DCMAKE_BUILD_TYPE=Release -DWITH_LIBDE265=ON -DWITH_LIBDE265_PLUGIN=ON -DWITH_X265=OFF -DWITH_AOM_DECODER=OFF \
    -DWITH_AOM_ENCODER=OFF -DWITH_DAV1D=OFF -DWITH_RAV1E=OFF -DWITH_SvtEnc=OFF -DWITH_EXAMPLES=OFF -DBUILD_TESTING=OFF \
    -DWITH_GDK_PIXBUF=OFF -DCMAKE_INSTALL_RPATH='$ORIGIN' >/dev/null
cmake --build "$work/heif" -j"$jobs" >/dev/null
cmake --install "$work/heif" >/dev/null
echo "$prefix"
