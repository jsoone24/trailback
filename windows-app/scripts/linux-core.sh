#!/usr/bin/env bash
# Builds trailbackd for the Linux packages and gathers what ships beside it:
#   src-tauri/binaries/trailbackd-<triple>             (externalBin, Swift runtime linked in)
#   src-tauri/binaries/onnx/libonnxruntime.so.1        (ONNX Runtime 1.29.0, MIT, official release)
#   src-tauri/binaries/models/dinov2-small-int8.onnx   (DINOv2-small int8, Apache-2.0)
#   src-tauri/binaries/tesseract/{lib,tessdata}        (Tesseract, its libraries, kor+eng data, Apache-2.0;
#                                                      copied from this computer's libtesseract + tesseract-ocr-kor/eng)
#   src-tauri/binaries/heif/{libheif.so.1,plugins/}     (libheif 1.17.6 + its libde265 plugin, LGPL 3.0, built by build-libheif.sh; libde265 itself is the system's)
# Downloads are pinned by SHA-256 and cached in src-tauri/binaries/download-cache.
set -euo pipefail
here="$(cd "$(dirname "$0")/.." && pwd)"
repo="$(cd "$here/.." && pwd)"
bin="$here/src-tauri/binaries"
cache="$bin/download-cache"
mkdir -p "$bin/onnx" "$bin/models" "$cache"

fetch() { # url sha256 file
    local url="$1" sum="$2" file="$cache/$3"
    if [ ! -f "$file" ] || ! echo "$sum  $file" | sha256sum -c --status; then
        curl -fL --retry 3 -o "$file.part" "$url"
        echo "$sum  $file.part" | sha256sum -c --quiet
        mv "$file.part" "$file"
    fi
}

ort=onnxruntime-linux-x64-1.29.0
fetch "https://github.com/microsoft/onnxruntime/releases/download/v1.29.0/$ort.tgz" \
    c3fddc4f139a045b0c4902c57410f0694f1c2fdf9b6939fbe38b1aeae7cd14ba "$ort.tgz"
tar -xzf "$cache/$ort.tgz" -C "$cache" "$ort/lib/libonnxruntime.so.1.29.0"
echo "5715f06d8992ca8eeeddcce43df3a7d38f97d537052126f558e912cb312460ca  $cache/$ort/lib/libonnxruntime.so.1.29.0" | sha256sum -c --quiet
cp "$cache/$ort/lib/libonnxruntime.so.1.29.0" "$bin/onnx/libonnxruntime.so.1"

fetch "https://huggingface.co/onnx-community/dinov2-small/resolve/8b1f705a3a7f6f062f6bdd21986c1583d3ef105d/onnx/model_quantized.onnx" \
    c179f8f7f592449c4c1bca4cd124a7538021428c5ffb89afde9503935b197efb dinov2-small-int8.onnx
cp "$cache/dinov2-small-int8.onnx" "$bin/models/dinov2-small-int8.onnx"

# Tesseract (libtesseract5 on Ubuntu 24.04, libtesseract4 on 22.04) and what it loads, for the AppImage.
lib=/usr/lib/x86_64-linux-gnu
tesslib="$(ls "$lib"/libtesseract.so.5 "$lib"/libtesseract.so.4 2>/dev/null | head -1 || true)"
tess="$(ls -d /usr/share/tesseract-ocr/*/tessdata 2>/dev/null | head -1 || true)"
if [ -z "$tesslib" ] || [ -z "$tess" ] || [ ! -e "$tess/kor.traineddata" ] || [ ! -e "$tess/eng.traineddata" ]; then
    echo "needs: sudo apt-get install libtesseract5 (or libtesseract4) tesseract-ocr-kor tesseract-ocr-eng" >&2; exit 1
fi
rm -rf "$bin/tesseract"; mkdir -p "$bin/tesseract/lib" "$bin/tesseract/tessdata"
# Everything libtesseract needs that is not part of the C/C++ runtime; the system's copies are used first at run time.
ldd "$tesslib" | awk '/=> \//{print $3}' | grep -vE '/(libc|libm|libdl|libpthread|librt|libgcc_s|libstdc\+\+|libgomp|libresolv)\.so' > "$bin/tesseract/needs.txt"
for path in "$tesslib" $(cat "$bin/tesseract/needs.txt"); do
    cp -L "$path" "$bin/tesseract/lib/$(basename "$path")"
done
# jbigkit (libjbig, a dependency of libtiff) is GPL-2+ and Trailback is MIT: swap in a stub of our own (see jbig-stub.c).
if [ -e "$bin/tesseract/lib/libjbig.so.0" ]; then
    cc -shared -fPIC -O2 -Wl,-soname,libjbig.so.0 -o "$bin/tesseract/lib/libjbig.so.0" "$here/scripts/jbig-stub.c"
fi
cp "$tess/kor.traineddata" "$tess/eng.traineddata" "$bin/tesseract/tessdata/"
# Both are bundled as resources (tauri.linux.conf.json), so a plain `tauri build` carries them.

# Licence texts the LGPL parts need to travel with (system copies; /usr/share/common-licenses on Debian and Ubuntu).
rm -rf "$bin/licenses"; mkdir -p "$bin/licenses"
for name in LGPL-3 GPL-3 Apache-2.0; do cp -L "/usr/share/common-licenses/$name" "$bin/licenses/$name.txt"; done

# libturbojpeg (libjpeg-turbo, BSD/zlib): the core decodes and writes JPEG with it when it loads, stb otherwise. Copied from this
# computer (libturbojpeg on Ubuntu, libturbojpeg0 on Debian, libjpeg-turbo on Fedora).
turbo="${TRAILBACK_TURBOJPEG:-$(ldconfig -p | awk '/libturbojpeg\.so\.0 /{print $NF; exit}')}"
if [ -z "$turbo" ]; then
    echo "needs: sudo apt-get install libturbojpeg" >&2; exit 1
fi
rm -rf "$bin/turbojpeg"; mkdir -p "$bin/turbojpeg"
cp -L "$turbo" "$bin/turbojpeg/libturbojpeg.so.0"

# libheif and its libde265 plugin, built here (see build-libheif.sh), travel in the packages beside the core. The HEVC decoder
# (libde265.so.0) is not shipped: the plugin uses the system's.
heif="$("$here/scripts/build-libheif.sh")"
rm -rf "$bin/heif"; mkdir -p "$bin/heif/plugins"
cp -L "$heif/lib/libheif.so.1" "$bin/heif/"
cp -L "$heif/lib/libheif/libheif-libde265.so" "$bin/heif/plugins/"

triple="$(rustc -vV | sed -n 's/^host: //p')"
scratch="${TRAILBACK_SCRATCH:-$repo/.build}"
PKG_CONFIG_PATH="$heif/lib/pkgconfig" swift build --package-path "$repo" --scratch-path "$scratch" -c release --product trailbackd --static-swift-stdlib \
    -Xlinker -rpath -Xlinker '$ORIGIN/../lib/Trailback/lib'
out="$bin/trailbackd-$triple"
cp "$scratch/release/trailbackd" "$out"
strip "$out"
echo "$out"
