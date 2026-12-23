# CHeifRuntime

Loads [libheif](https://github.com/strukturag/libheif) at run time and decodes the primary picture of a HEIC/HEIF file.

- **Why:** Windows reads HEIC through WIC only when Microsoft's HEIF and HEVC Video Extensions are installed, and the HEVC one can be paid. The Windows installer no longer ships libheif or libde265 (HEVC patents); the app asks the user to install Microsoft's extension instead. This backend stays for a developer or user who puts their own libheif beside the program or points `TRAILBACK_LIBHEIF` at it.
- **Where it looks:** `TRAILBACK_LIBHEIF`, else `heif.dll` or `libheif.dll` beside the program. The library is loaded by full path, so its own DLLs (libde265) come from the same folder.
- **Version:** libheif 1.17 or later (it needs the transformation-property calls to apply the crop).
- **Output:** as ImageIO on the Mac. The crop (`clap`) is applied; rotation and mirroring are not, because the core turns the picture by its EXIF orientation.
- **Licence:** libheif and libde265 are LGPL-3.0. Loading them as separate DLLs that the user can replace keeps the app's own code under its licence. No libheif header is vendored here: only the few calls used are declared.

Linux keeps the linked backend in `LinuxImaging`. The Mac uses ImageIO.
