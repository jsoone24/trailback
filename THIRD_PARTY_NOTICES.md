# Third-party notices

Trailback's own code is under the MIT licence (`LICENSE`). The parts below come from others and
keep their own licences. This file, `LICENSE` and the `licenses/` folder ship with every Windows
and Linux build (Windows: the install folder's `resources`; Linux: `/usr/lib/Trailback/licenses`) and are shown in Settings under
"오픈소스 라이선스". Full licence texts are in `licenses/`.

## Built into the program

| Part | Licence | Notice |
| --- | --- | --- |
| LZFSE, © 2015-2016 Apple Inc. (`Sources/CLZFSE`) | BSD 3-Clause | `Sources/CLZFSE/LICENSE`. The licence and copyright travel with binaries; Apple's name is not used to promote Trailback. |
| stb_image, stb_image_resize2, stb_image_write, Sean Barrett (`Sources/CStbImage`) | Public domain or MIT | End of each header. |
| ONNX Runtime C API headers, © Microsoft (`Sources/COnnx/onnxruntime`) | MIT | `licenses/ONNXRuntime-LICENSE.txt` |
| swift-crypto, © The SwiftCrypto Project, with BoringSSL (Google, OpenSSL and ISC licensed parts) | Apache 2.0; BoringSSL | `licenses/Apache-2.0.txt`, `licenses/SwiftCrypto-NOTICE.txt`, `licenses/BoringSSL-LICENSE.txt` |
| Swift runtime, standard library and Foundation (statically linked on Linux; DLLs beside the core on Windows) | Apache 2.0 with Runtime Library Exception | `licenses/Swift-LICENSE.txt`. The Windows runtime folder holds the Swift runtime DLLs, Foundation, `_FoundationICU.dll` (ICU, Unicode licence) and the Visual C++ runtime (`MSVCP140`, `VCRUNTIME140`, redistributable under Microsoft's terms). |
| SQLite | Public domain | |

## Screen (Tauri app)

| Part | Licence |
| --- | --- |
| Tauri 2 and its plugins (dialog, opener, window-state), wry, tao | Apache 2.0 or MIT |
| About 220 other Rust crates (Windows) and 290 (Linux), nearly all MIT or Apache 2.0 | MIT, Apache 2.0, BSD, ISC, Zlib, Unicode-3.0 (ICU4X data), MPL-2.0 |
| React, React DOM, scheduler | MIT |
| MapLibre GL JS and its helpers (maplibre-gl-style-spec, geojson-vt, vt-pbf, pbf, earcut, kdbush, potpack, @mapbox/*) | BSD 3-Clause, BSD 2-Clause, ISC, MIT |
| zustand, gl-matrix, bidi-js and other small npm packages | MIT |

The MPL-2.0 crates (`cssparser`, `selectors`, `dtoa-short`, `option-ext` and their macro crates)
are used unmodified. Their source is on crates.io under the versions in `windows-app/src-tauri/Cargo.lock`.

The WebView2 runtime (Windows) and WebKitGTK (Linux) are the system's web engines, not part of
this package. The Windows installer fetches Microsoft's WebView2 bootstrapper when it is missing.

## Shipped beside the program

| Part | Platform | Licence | Notice |
| --- | --- | --- | --- |
| ONNX Runtime 1.29.0 (`onnxruntime.dll`, `libonnxruntime.so.1`), unmodified official release | Windows, Linux | MIT, with bundled third-party components | `licenses/ONNXRuntime-LICENSE.txt`, `licenses/ONNXRuntime-ThirdPartyNotices.txt` |
| DINOv2-small, int8 ONNX file `dinov2-small-int8.onnx` (Meta AI; ONNX export by onnx-community, commit `8b1f705a`), used unchanged | Windows, Linux | Apache 2.0 | `licenses/Apache-2.0.txt`. Trailback did not train, fine-tune or distil it. |
| libheif 1.17.6 (HEIC), `libheif.so.1`, and its libde265 plugin `libheif-libde265.so` | Linux | LGPL 3.0 or later (parts MIT) | See "LGPL libraries" below |
| libde265 (HEVC decoder) | Not shipped | LGPL 3.0 or later | Loaded from the system if the person installed it (HEVC patents; `libde265-0` on Debian and Ubuntu, a dependency of the `.deb`) |
| Tesseract OCR library, its Korean and English data (`kor.traineddata`, `eng.traineddata`) and the libraries it loads | Linux (AppImage, deb, rpm) | Apache 2.0; the libraries keep their own licences | `licenses/Tesseract-LICENSE.txt`; the libraries it loads are listed under "Libraries inside the Linux packages" |
| libjpeg-turbo (`libturbojpeg.so.0`), unmodified; the core uses the system's copy first | Linux (AppImage, deb, rpm) | IJG licence, Modified BSD and zlib licence | Text at <https://github.com/libjpeg-turbo/libjpeg-turbo/blob/main/LICENSE.md>; the system's copy is under `/usr/share/doc/libjpeg-turbo*` |
| Pretendard fonts v1.3.9, © Kil Hyung-jin, unmodified | all | SIL Open Font License 1.1 | `Sources/Journey/Resources/Fonts/OFL.txt` (also in `resources/Fonts`) |

Tesseract is loaded at run time and called through a small C shim. On Windows the system's own
OCR (Windows.Media.Ocr) and imaging (WIC) are used; nothing of theirs is shipped.

### LGPL libraries on Linux (libheif)

libheif and its plugin are loaded at run time from separate files (`dlopen` / `LoadLibrary`). Trailback does not link
them into its own programs, and you can replace them with your own build of the same version
or a compatible one: put the new `libheif.so.1` into the package's `lib` folder and the plugin into `lib/heif-plugins`.

The corresponding source is the unmodified upstream release:

- libheif 1.17.6: https://github.com/strukturag/libheif/releases/tag/v1.17.6 (SHA-256 of the tarball `8390baf4913eda0a183e132cec62b875fb2ef507ced5ddddc98dfd2f17780aee`)
- Build recipe: `windows-app/scripts/build-libheif.sh`.

Written offer: for three years after you received a copy, we will send the source of this library
libraries, as built into the package, on request. Licence texts: `licenses/LGPL-3.0.txt`,
`licenses/GPL-3.0.txt`. The HEVC encoder x265 (GPL) is not included.

## Libraries inside the Linux packages

The `.deb`, `.rpm` and AppImage carry these beside the core (`/usr/lib/Trailback/lib`). Systems that have
Tesseract installed use their own copies first. All are shared libraries, unmodified, and can be replaced
by the user's own build of the same version.

| Part | Licence |
| --- | --- |
| libheif 1.17.6 and its libde265 plugin (built by `windows-app/scripts/build-libheif.sh` from the upstream tarball, pinned by SHA-256, no encoders; the HEVC decoder libde265 itself is not shipped) | LGPL 3.0 or later |
| Tesseract, Leptonica | Apache 2.0, BSD 2-Clause |
| libarchive, libpng, libwebp, libopenjp2, libtiff, libjpeg-turbo, libgif, libdeflate, libbz2, liblz4, libzstd, zlib, libxml2, libicu | BSD, MIT, zlib or similar permissive licences (ICU: Unicode licence) |
| libnettle, libacl | LGPL (used under the LGPL option) |
| `libjbig.so.0` | Trailback's own stub (`windows-app/scripts/jbig-stub.c`, MIT). The real jbigkit is GPL-2+ and is not shipped; JBIG-compressed TIFF is not supported. |

For the LGPL parts, the source is the upstream release named above; on request Trailback also supplies it.

## Data

| Data | Source | Licence and condition |
| --- | --- | --- |
| Base map tiles and styles | OpenFreeMap (https://openfreemap.org), fetched while the app runs | Map data © OpenStreetMap contributors (ODbL 1.0); schema and styles © OpenMapTiles (CC BY 4.0) and OpenFreeMap. The credit must stay visible: MapLibre's attribution control shows it, and a book's map page prints it. |
| Road and place packs | Built by Trailback from OpenStreetMap data and fetched from the project's release page | © OpenStreetMap contributors, ODbL 1.0. A pack is a derived database; it must stay under ODbL and carry the credit. |
| Offline map areas | OpenStreetMap, from Overpass (only after the user agrees) or from files the user imports | © OpenStreetMap contributors, ODbL 1.0. |
| Time zone boundaries | timezone-boundary-builder 2026f (Evan Siroky), indexed by Trailback | ODbL 1.0, from OpenStreetMap data. Text and source in `Sources/Journey/Resources/TimeZones` (`ODbL-1.0.txt`, `NOTICE.txt`, `Manifest.json`). The index is a derived database and is offered under ODbL; the generator scripts are in `script/`. |
| `zone.tab` | tz database | Public domain |
| Airports | OurAirports | Public domain |

Maps drawn from OpenStreetMap must show "© OpenStreetMap contributors".

## Not shipped

No HEVC decoder ships in the Windows installer. HEIC photos are read by Windows itself (WIC) when Microsoft's HEVC Video Extensions are installed; the app points to the Microsoft Store page when they are missing.


Apple's system frameworks (ImageIO, Vision, MapKit, PDFKit) are called on the Mac only. Apple
fonts, SF Symbols and Apple icons must not go into the Windows or Linux packages. Apple Vision
output is not used to train anything; it only set a few distance thresholds.
