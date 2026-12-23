# Trailback on Windows and Linux

[README](../README.md) · [User guide](GUIDE.md) · [한국어](WINDOWS_LINUX.ko.md)

Trailback on Windows and Linux calculates times, places and routes with the same code as the Mac app. The [user guide](GUIDE.md) explains how to use it. This page covers installation and what's different.

## Requirements

- Windows 10 or 11, 64-bit. The installer downloads Microsoft's WebView2 if it is missing.
- 64-bit Linux with glibc 2.35 or later, such as Ubuntu 22.04.

We installed the Linux packages and started the background program, `trailbackd`, on Ubuntu 22.04 and 24.04, Debian 12 and Fedora 41. We've checked the app window only on Ubuntu 22.04.

## Install

Download the file for your system from the [0.1.0 release](https://github.com/jsoone24/trailback/releases/tag/v0.1.0-windows-linux). To check a download, compare it with `SHA256SUMS` in the same release.

### Windows

1. Run `Trailback_0.1.0_x64-setup.exe`.
2. The installer isn't code signed, so SmartScreen may show a warning. If you trust the source of the download, click **More info**, then **Run anyway**.

Trailback installs for the current user and doesn't need administrator rights.

### Linux

| File | Install |
|---|---|
| deb (Ubuntu, Debian) | `sudo apt install ./Trailback_0.1.0_amd64.deb` |
| rpm (Fedora) | `sudo dnf install ./Trailback-0.1.0-1.x86_64.rpm` |
| AppImage | `chmod +x Trailback_0.1.0_amd64.AppImage`, then run it |

The AppImage needs `tzdata`, `libwayland-client0`, `libgbm1`, `libegl1` and `libgles2` from the system. Desktop systems usually have them.

## HEIC photos

iPhone photos are often HEIC files, which need an HEVC decoder. Trailback doesn't include one because of patents, so install it on your system:

- **Windows**: Install HEVC Video Extensions from the Microsoft Store.
- **Ubuntu, Debian**: The deb installs `libde265-0`. For the AppImage, run `sudo apt install libde265-0`.
- **Fedora**: Turn on RPM Fusion, then run `sudo dnf install libheif-freeworld`.

Then right-click the photo folder in Trailback and choose **Import New Photos** again.

## Open a library from a Mac

1. Copy the whole `.trailback` or `.journeylibrary` folder. Copy the original photo folders separately.
2. In Trailback, choose **Open Library…** and select the folder.
3. If Trailback can't find a photo folder, right-click it and reconnect it to its new location.

## Differences from the Mac app

| | Mac | Windows and Linux |
|---|---|---|
| Background map | Apple Maps, with satellite | OpenFreeMap, no satellite |
| Place search | Offline place data, and Apple Maps on some older trips | OpenStreetMap place data |
| Reading text in photos | Apple Vision | Windows OCR, or Tesseract on Linux |
| Comparing photos | Apple Vision | DINOv2-small, run with ONNX Runtime |
| RAW | Decoded by macOS | The preview stored in the file |
| Shortcuts | ⌘ | Ctrl |

Text recognition, photo comparison and line breaks in books can differ slightly.

## Known limitations

- **Find Routes Again** can take more than 10 minutes on Windows for a trip with thousands of photos. An earlier build sometimes stopped with an error on one large trip. We don't know why. It didn't happen in five runs of this version.
- A large library opens more slowly from a slow external drive than from an internal one.
- Importing photos is slower than on a Mac. In a test with 20,000 generated photos, it took about 9 seconds on a Mac, 18 on Linux and 37 on Windows.
- If a library has no stored thumbnails, some photos may appear without one.
- On Linux, Trailback skips files whose names aren't valid UTF-8. The import result shows how many.
- Trailback can take a few minutes to notice new photos in a network folder.

## Privacy

Trailback processes photos, locations and journal entries on your PC. The background map comes from OpenFreeMap, which can see your IP address and the area on screen or in a book. The [README](../README.md#privacy) lists every service Trailback connects to and how to turn off automatic downloads.

ONNX Runtime, which compares photos, has built-in usage reporting. Trailback turns it off. Windows may still record ONNX Runtime's events on your PC through its own event log system (ETW). We haven't confirmed whether Windows diagnostics can send those to Microsoft.

## Uninstall

Uninstalling Trailback keeps your libraries and photos. On Linux these folders stay too, and you can delete them:

- `~/.cache/com.trailback.app/`
- `~/.local/share/io.github.jsoone24.trailback/`
- `~/.local/share/Trailback/`

## Build

The app is a Tauri web view in [`windows-app/`](../windows-app/) that talks to the Swift program `trailbackd`. You need Swift 6.3, Node 22, Rust and the Tauri prerequisites.

### Build on Windows

Install Swift for Windows and the Visual Studio Build Tools. In an x64 Native Tools PowerShell with `SDKROOT` set, run:

```powershell
cd windows-app
npm ci
.\scripts\windows-core.ps1 -Sqlite <folder with sqlite3.h> -SqliteLib <folder with sqlite3.lib>
npx tauri build
```

### Build on Linux

Build in the Ubuntu 22.04 image described in [`windows-app/docker/ubuntu2204.Dockerfile`](../windows-app/docker/ubuntu2204.Dockerfile), then run `scripts/appimage-strip-hevc.sh` from `windows-app`. It removes the HEVC decoder and the GPL-licensed JBIG library that the AppImage tool copies in.

### Work on the screen only

Run `npm ci`, then `npm run dev` in `windows-app`. It uses made-up data and doesn't need Swift. [TRAILBACKD.md](TRAILBACKD.md) (Korean) describes the messages between the screen and `trailbackd`.

## Licenses

Trailback is under the MIT License. [THIRD_PARTY_NOTICES.md](../THIRD_PARTY_NOTICES.md) lists the included components and their licenses. Map data © OpenStreetMap contributors, ODbL 1.0.
