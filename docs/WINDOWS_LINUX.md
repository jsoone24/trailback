# Trailback on Windows and Linux

[README](../README.md) · [한국어](WINDOWS_LINUX.ko.md)

The Windows and Linux app uses the same Swift core as the Mac app for time, place and route calculations. Its screen is a Tauri web view in [`windows-app/`](../windows-app/).

## Requirements

- Windows 10 or 11, 64-bit. The installer downloads Microsoft's WebView2 if it is missing.
- 64-bit Linux with glibc 2.35 or later, such as Ubuntu 22.04. Installing the packages and starting the core were checked on Ubuntu 22.04 and 24.04, Debian 12 and Fedora 41. The app window has been checked only on Ubuntu 22.04.

## Install

Download the files from the [0.1.0 release](https://github.com/jsoone24/trailback/releases/tag/v0.1.0-windows-linux).

**Windows**: Run `Trailback_0.1.0_x64-setup.exe`. The installer has no code signature, so SmartScreen may show a warning. If you trust the source of the download, click **More info**, then **Run anyway**. It installs for the current user and needs no administrator rights.

**Linux**:

| File | Install |
|---|---|
| deb (Ubuntu, Debian) | `sudo apt install ./Trailback_0.1.0_amd64.deb` |
| rpm (Fedora) | `sudo dnf install ./Trailback-0.1.0-1.x86_64.rpm` |
| AppImage | `chmod +x Trailback_0.1.0_amd64.AppImage`, then run it |

The AppImage needs `tzdata`, `libwayland-client0`, `libgbm1`, `libegl1` and `libgles2` from the system. Desktop installs usually have them.

You can check a download against `SHA256SUMS` in the release.

## HEIC photos

HEIC photos need an HEVC decoder. Trailback does not include one because of patents.

- **Windows**: Install HEVC Video Extensions from the Microsoft Store.
- **Ubuntu, Debian**: The deb installs `libde265-0`. For the AppImage, run `sudo apt install libde265-0`.
- **Fedora**: Turn on RPM Fusion, then run `sudo dnf install libheif-freeworld`.

Afterwards, choose "Import New Photos" on the folder again.

## Libraries from a Mac

Copy the whole `.trailback` or `.journeylibrary` folder and open it with "Open Library…". Copy the original photo folders separately. If Trailback cannot find a photo folder, right-click it and reconnect it to its new location.

## Differences from the Mac app

| | Mac | Windows and Linux |
|---|---|---|
| Background map | Apple Maps, with satellite | OpenFreeMap, no satellite |
| Place search | Offline place data, and Apple Maps on some older trips | OpenStreetMap place data |
| Reading text in photos | Apple Vision | Windows OCR, or Tesseract on Linux |
| Comparing photos | Apple Vision | DINOv2-small through ONNX Runtime |
| RAW | Decoded by macOS | The preview stored in the file |
| Shortcuts | ⌘ | Ctrl |

Text recognition, photo comparison and line breaks in books can differ slightly.

## Known limitations

- **Find Routes Again** can take more than 10 minutes on Windows for a trip with thousands of photos. An earlier build sometimes stopped with an error on one large trip. The cause is unknown, and it did not happen in five runs of this version.
- Opening a large library from a slow external drive takes longer than from an internal drive.
- Importing is slower than on a Mac. In a test with 20,000 generated photos it took about 9 seconds on a Mac, 18 on Linux and 37 on Windows.
- If a library has no stored thumbnails, some photos may appear without one.
- On Linux, files whose names are not valid UTF-8 are skipped. The import result shows how many.
- New photos in a network folder can take a few minutes to be noticed.

## Privacy

Photos, locations and journal entries are processed on your PC. The background map comes from OpenFreeMap, which can see your IP address and the area on screen or in a book. Missing road and place data comes from GitHub Releases, as described in the [README](../README.md#privacy).

Trailback turns off the usage reporting built into ONNX Runtime. Windows may still record its local ETW events. We have not confirmed whether Windows diagnostics can send those to Microsoft.

## Remove

Uninstalling keeps your libraries and photos. On Linux, these folders also stay and can be deleted: `~/.cache/com.trailback.app/`, `~/.local/share/io.github.jsoone24.trailback/` and `~/.local/share/Trailback/`.

## Build

You need Swift 6.3, Node 22, Rust and the Tauri prerequisites.

**Windows**: Install Swift for Windows and the Visual Studio Build Tools. In an x64 Native Tools PowerShell with `SDKROOT` set, run:

```powershell
cd windows-app
npm ci
.\scripts\windows-core.ps1 -Sqlite <folder with sqlite3.h> -SqliteLib <folder with sqlite3.lib>
npx tauri build
```

**Linux**: Build in the Ubuntu 22.04 image described in [`windows-app/docker/ubuntu2204.Dockerfile`](../windows-app/docker/ubuntu2204.Dockerfile), then run `scripts/appimage-strip-hevc.sh` from `windows-app`. It removes the HEVC decoder and the GPL-licensed JBIG library that the AppImage tool copies in.

To work on the screen alone, run `npm run dev` in `windows-app`. It uses made-up data and does not need Swift.

The core's messages are described in [TRAILBACKD.md](TRAILBACKD.md) (Korean).

## Licenses

Trailback is under the MIT License. Included components and their licenses are listed in [THIRD_PARTY_NOTICES.md](../THIRD_PARTY_NOTICES.md). Map data © OpenStreetMap contributors, ODbL 1.0.
