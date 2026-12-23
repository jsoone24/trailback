# CTurboJPEG

Loads libturbojpeg at run time (Linux) and decodes or encodes JPEG with it, much faster than the bundled stb code.

- **Where it looks:** `libturbojpeg.so.0`, else `libturbojpeg.so`. Without it, every call returns NULL and the core falls back to stb.
- **Decode:** shrinks by 1/2, 1/4 or 1/8 inside the inverse transform while the longer side stays at least the wanted size. CMYK files are left to the fallback.
- **Encode:** 4:2:0 at the given quality, as stb writes.
- **Packages:** the deb and rpm depend on libturbojpeg (`libturbojpeg0`, `libjpeg-turbo`); the AppImage bundles it.
- **Licence:** libjpeg-turbo is BSD-style (IJG and Modified BSD, zlib for TurboJPEG). Loaded as a separate library.
