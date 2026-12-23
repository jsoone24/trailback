# Trailback

Trailback turns a folder of travel photos into a map of your trip, one day at a time. It works out the route from the time and location saved in each photo. You can correct the route, write journal entries between photos and export the trip as a PDF book. Your original photos are never changed.

[Download](#download) · [Create your first trip](#create-your-first-trip) · [User guide](docs/GUIDE.md) · [Privacy](#privacy) · [한국어](README.ko.md)

![A whole trip on one map: drives, flights as arcs, and the places with the most photos named](screenshots/trip-map.jpg)

![One day: the drive between photo stops on the map, and that day's photos and moves in order beside it](screenshots/day-map.jpg)

## Download

| System | Requirements | Download |
|---|---|---|
| Mac | Apple silicon, macOS 14 or later | [1.0](https://github.com/jsoone24/trailback/releases/tag/v1.0) |
| Windows | Windows 10 or 11, 64-bit | [0.1.0](https://github.com/jsoone24/trailback/releases/tag/v0.1.0-windows-linux) |
| Linux | 64-bit, glibc 2.35 or later (deb, rpm or AppImage) | [0.1.0](https://github.com/jsoone24/trailback/releases/tag/v0.1.0-windows-linux) |

The app is in English and Korean.

### Install on a Mac

1. Download `Trailback-1.0.dmg`. You don't need the road and place packs listed on the releases page.
2. Open the disk image and drag Trailback to Applications.
3. Open Trailback. The app isn't signed with an Apple Developer ID or notarized, so macOS may say it can't verify it. If you trust the source of the download, click **Done**, go to **System Settings → Privacy & Security** and click **Open Anyway** next to Trailback.

Trailback won't run on Intel Macs. It follows your Mac's language. To change the language for this app only, go to **System Settings → General → Language & Region → Applications**.

### Install on Windows or Linux

The Windows installer isn't code signed, so SmartScreen may show a warning. If you trust the source of the download, click **More info → Run anyway**.

[Trailback on Windows and Linux](docs/WINDOWS_LINUX.md) covers the Linux packages, HEIC photos and the differences from the Mac app.

## Create your first trip

These steps use the Mac app. On Windows and Linux, press Ctrl where you see ⌘.

1. Choose **File → New Library…**. The library stores photo details and previews. The photos themselves stay in their folders.
2. Click **Add Photo Folder…** in the sidebar.
3. Click **New Trip…** in the sidebar. Trailback suggests dates and photos from the pictures that aren't in a trip yet.
4. Click **Find Routes Again** once to trace the roads you took. On Windows this can take more than 10 minutes for a large trip.
5. Click a line on the Day Map to see that leg in the itinerary, and correct it if it's wrong.

The [user guide](docs/GUIDE.md) explains how to read the map, fix routes and photos, write a journal and make a book.

## Privacy

Trailback processes your photos, capture times and journal entries on your computer. It does connect to the internet for maps, and those requests can show which area you visited.

| Service | When Trailback connects | What the service can learn |
|---|---|---|
| Apple Maps (Mac) | Loading the map background or the maps for a PDF | The area on screen or in the book. Trips approved for Apple search in an earlier version also send the search text and visible area. |
| OpenFreeMap (Windows, Linux) | Loading the map background or the maps for a PDF | Your IP address and the area on screen or in the book |
| GitHub Releases | Fetching missing road and place data, automatically by default | Your IP address, file names and byte ranges. These can reveal the approximate area and display languages. |
| OpenStreetMap public server (Overpass) | Only with your consent, when the road data lacks coverage | A latitude/longitude rectangle around the leg, expanded by a few hundred meters to 1.5 km |

Trailback calculates routes on your computer and never sends a list of route coordinates to a directions service.

To stop automatic road and place downloads, open Settings (⌘,) and turn off **Download from the Internet When Missing from the Offline Map**. Where data is missing, Trailback then joins your photos with straight lines in time order. To clear the cache as well, delete the areas under **Offline Map (OpenStreetMap) → Automatically Downloaded Areas**.

[Map downloads and storage](docs/MAP_DOWNLOADS.md) lists download sizes. [Data sources](docs/DATA_SOURCES.md) describes each request in detail.

## Backup

Copy the whole library folder (`.trailback`, or `.journeylibrary` in older versions). It doesn't contain your original photos, so back those up separately.

## Known limitations

- Trailback doesn't import videos or read the Photos app library.
- A trip with almost no location data shows photos by date, without a route.
- Train travel is a guess, based on nearby railways, travel time and photo scenes.
- A book holds up to 40 photos per day.

See the full lists for [all systems](docs/GUIDE.md#known-limitations) and for [Windows and Linux](docs/WINDOWS_LINUX.md#known-limitations).

## Build from source

For Windows and Linux, see [Build](docs/WINDOWS_LINUX.md#build). The Mac app needs Xcode 26 or later (macOS 26 SDK, Swift 6) and was checked with Xcode 27.3 and Swift 6.4.4. It runs on macOS 14 or later.

```sh
swift test
./script/build_and_run.sh --release
```

The script builds `dist/Trailback.app` and opens it. Quit Trailback first if it's running. The app is signed ad hoc for your own Mac. In the code, the Swift modules still use the working name Journey.

CI runs `swift test --disable-sandbox --experimental-maximum-parallelization-width 3`. Tests use only synthetic data; don't add real photos to the repository. [script/README.md](script/README.md) describes the build and time zone scripts.

## License

Trailback's code is under the [MIT License](LICENSE). Map data © OpenStreetMap contributors, ODbL.

[Data sources](docs/DATA_SOURCES.md) covers the bundled fonts, time zone boundaries and airport data. [Third-party notices](THIRD_PARTY_NOTICES.md) lists the components in the Windows and Linux packages.
