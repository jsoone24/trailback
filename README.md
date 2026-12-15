# Trailback

Trailback is a macOS app for looking back on a finished trip through its photos, on a map, by date and with your own notes. It never changes your original photos; it only refers to their folders, and all processing happens on this Mac.

The app's interface is in English and Korean and follows your Mac's language setting. To use a different language for Trailback only, choose it in System Settings → General → Language & Region → Applications. [한국어](README.ko.md)

![A whole trip on one map: drives, flights as arcs, and the places with the most photos named](screenshots/trip-map.jpg)

![One day: the drive between photo stops on the map, and that day's photos and moves in order beside it](screenshots/day-map.jpg)

## Download

Download `Trailback-1.0.dmg` from the [latest release](https://github.com/jsoone24/trailback/releases/latest), open it and drag Trailback to Applications. It needs macOS 14 or later.

Trailback is not signed with an Apple Developer ID or notarized, so the first time you open it macOS says it cannot verify the app. Click "Done", then open System Settings → Privacy & Security, scroll down to the message about Trailback and click "Open Anyway", and confirm. After that it opens normally.

Why the warning: Apple only skips it for apps signed with a paid Apple Developer ID and checked by Apple (notarized), and this free project is not. The app does nothing hidden, and its full source is in this repository. Your photos, notes and capture times never leave your Mac. The only things it reaches over the network are Apple Maps (the map background, map search and book maps), this repository's releases on GitHub (small pieces of the road and place packs) and, only after you agree in a window, the OpenStreetMap public server. The optional local AI (Ollama) runs on your Mac itself. See Privacy below for the details.

## Build and run

The app runs on macOS 14 or later. Building it needs Xcode 26 or later (the macOS 26 SDK, Swift 6). Checked with Xcode 27.3 and Swift 6.4.4.

```sh
swift test
./script/build_and_run.sh --release
```

This builds and opens `dist/Trailback.app`. If Trailback is already running, quit it first. The code keeps its working name, Journey, for its Swift modules; the app itself is called Trailback.

A build made this way is signed ad hoc for your own Mac.

## How to use it

1. **Create a library**: File → New Library…. A library (`.trailback`) holds only photo information and previews. Libraries created before the rename (`.journeylibrary`) still open.
2. **Add a photo folder**: "Add Photo Folder…" in the sidebar. Trailback reads JPEG, HEIC/HEIF, PNG, TIFF and camera RAW files that macOS can open (Canon CR2/CR3, Nikon NEF, Sony ARW, Fujifilm RAF, Olympus ORF, Panasonic RW2, Pentax PEF, DNG and others). Videos are not imported. When new photos appear in a folder, Control-click the folder and choose "Import New Photos".
3. **Create a trip**: "New Trip…" in the sidebar. Trailback suggests dates and photos from photos that are not yet in any trip. If every photo is already in a trip, the new trip starts empty. A library can hold many trips; click in the sidebar to switch between them.
4. **View the maps**: the Trip Map and the Day Map. All lines are drawn thin and are told apart by three styles:
   - Solid: recorded location tracks and routes you confirmed or saved yourself
   - Short dashes: routes inferred from photo locations along roads; fast long-distance travel is drawn as a flight arc
   - Faint dashes: sections only connected because there is no evidence
5. **Fix a leg**: In the itinerary on the right, each move row reads "time · from → to · distance". Click the travel-mode icon at its left to change the mode, or draw the route yourself with "Draw Route" in the Trip menu. Clicking a line on the Day Map takes you to its move row. Changes are saved at once and other legs stay as they are. For a new trip, click "Find Routes Again" in the toolbar once to draw routes along roads; after that, adding or fixing photos recalculates on its own. The status line tells you when you need to click it again. No offline map comes with the app: with the download setting on (the default), it fetches the pieces of the prebuilt road and place packs that the trip needs from the project's GitHub Releases (https://github.com/jsoone24/trailback/releases) without asking (see Privacy). If you turn the download setting off, legs are drawn as straight dashed lines between photos in time order unless you build an offline map yourself (see Known limitations).
6. **Write a journal entry**: Hover between rows of the itinerary and click the "Text" button that appears. Click a saved entry once to keep writing, and save with ⌘S (it also saves on its own when you pause). "Photo Options → Start New Group Here" on a photo puts the chosen photos in a group of their own.
7. **Export a book**: "Make Book" in the toolbar (or "Make Book (PDF)…" in the Trip menu). Every day with photos becomes a chapter; choose "This Day Only" or "Whole Trip". For days with many photos, 40 photos are picked evenly across the day, and the last page holds that day's map and its map attribution.
8. **Fix a photo's time or location**: In a photo's "Photo Options", choose "Change Time", "Move Location on Map", "Move in Itinerary" or "Remove from Trip". The original is never changed; only a record of the correction is kept.

The actions under the "Edit Trip" button on the trip screen, and changing a photo's time, moving its location and removing it from the trip, are also in the **Trip** menu in the menu bar (Make Book ⇧⌘E). To move between dates, click the day strip and use ↑ and ↓. New Trip is also in the File menu (⌘N).

## What the app assumes on its own

Every assumption is kept as a record you can undo, and your own corrections always take priority.

- **Photos with no time zone** (older phones and cameras): Trailback follows the time zone of the photo nearest in time from the same trip. If there is none, it uses the trip's time zone.
- **Coordinates (0, 0)**: treated as having no location.
- **Photos from places too far away to reach**: A photo somewhere you could not physically have gone and come back from between the photos before and after it is left out of the route only, and shown separately under "Photos left off the map route" inside its photo group. Photos whose recorded location error is over 1 km are gathered under "Photos not on the map route" at the end of that day's itinerary. These are often photos someone else sent you, or photos that still carry the departure location after a flight.

## Privacy

- Your photos and notes never leave this Mac.
- **Apple MapKit** is used only for the map background, for map search, and for the map pictures in a book. Map search uses Apple only on a trip that was approved for Apple in an earlier build (it sends the typed text and the visible map area); other trips search only the offline place data and the trip's own places. The book's map pictures ask Apple for the map tiles of each day's area. No photo, capture time, journal text or route coordinate list is sent for these.
- **Routes** are calculated from OpenStreetMap data on this Mac. They are drawn in this order: recorded location track, saved road, flight arc, faint unconfirmed straight line. Trailback does not use Apple directions or any other directions service, and does not send your travel coordinates anywhere to find routes.
- **Area names** on photo groups and day headers (neighborhood, district, city) are not asked of Apple. They come from OpenStreetMap place data on this Mac, or from the place pack described below, and are kept in the library. In Korean, names are picked in the order Korean, English, original; in English, English then original. A photo group shows the original name beside the chosen one when they differ. Names are never machine-translated; where there is no data or no name nearby, no area name is shown.
- **OpenStreetMap data**: When finding routes, Trailback first takes the road, rail and ferry map for each area it needs from the offline map on this Mac and keeps it in the library. Areas missing from the offline map are downloaded only while "Download from the Internet When Missing from the Offline Map" is on in Settings (⌘,) (on by default). When it is off, nothing is downloaded and legs without map data are drawn as straight lines between photos in time order. The sources are:
  - **Prebuilt road pack (static host)**: OpenStreetMap roads, railways and ferries for the whole world, prepared in advance. Without asking, including when it recalculates on its own, the app fetches only the parts a trip needs, in 64 KB pieces (HTTP range requests). It sends only which file and which piece it wants; no coordinates, photos, capture times, names or notes. Because one piece covers a small area, though, the server can learn roughly where you traveled and this Mac's IP address. A piece is used only when it matches the hash in the pack's index. If a piece cannot be fetched, the leg is drawn as a straight line between photos in time order, with no error window, and fetched again at the next calculation; a server that failed is not asked again for 5 minutes. The whole pack is about 25 GB but is never downloaded whole: the download is the pack index (about 7 MB, once) plus the pieces along the trip. Calculated against the worldwide pack, a one-week trip took 11–30 MB in a single city and 49–119 MB when driving about 1,500 km. Fetched pieces are kept in this Mac's cache folder (`~/Library/Caches/com.trailback.app/RoadPack`) up to 512 MB, oldest unused first out. The pack is hosted as a release of this repository (https://github.com/jsoone24/trailback/releases); the app trusts only the pack whose index hash is written in `HostedRoadPackClient.swift`.
  - **Prebuilt place pack (static host)**: When there is no place and transit data on this Mac, the area names, landmarks and airports for photo groups are looked up in a place pack hosted beside the road pack. It follows the same setting and is fetched the same way without asking (64 KB pieces, HTTP range requests, hash check). It sends only the file name and piece position; the name files it asks for show which languages the app displays. The whole pack is about 985 MB with names in 34 languages; only the name files for the languages the app shows are fetched. With an earlier 413 MB version of the pack, a synthetic one-week trip around one city and its outskirts fetched 4.5 MB. Pieces are kept in the cache folder (`~/Library/Caches/com.trailback.app/PlacePack`) up to 128 MB. If a piece cannot be fetched, names already attached stay and it is fetched again at the next calculation. Train and bus line names and the place-search list are not in the pack; they need the place and transit data. It is hosted as a release of this repository beside the road pack.
  - **OpenStreetMap public server (Overpass, overpass-api.de)**: Only for areas the road pack could not fill, and only after you agree in a confirmation window. With no offline map connected, that window appears when you click "Find Routes Again" ("No offline map is connected": "Send and Find Routes" or "Find Routes Without Sending") or choose Trip → "Download Maps…". Route finding does not ask this server when a pack is available, and recalculations the app starts on its own never send anything to it. The only thing sent is a latitude/longitude rectangle around the travel between photos, widened by a few hundred meters to 1.5 km; photos, capture times, names and notes are never sent. Because the rectangle is small, though, the server can learn roughly where you traveled.

  Downloaded areas can be deleted in Settings under "Offline Map (OpenStreetMap)" → "Automatically Downloaded Areas", which also deletes the cached pieces. Map data © OpenStreetMap contributors, ODbL.
- **Local AI (Ollama)**: Off on a new install. If this Mac has an image model such as Gemma and you turn it on under "AI on This Mac (Advanced)" in Settings (⌘,), then during "Find Routes Again" Trailback reads the scenes of the photos at both ends of a move (inside a train, an airport, a street and so on) to tell train travel from road travel. Turn on "Read Photos When Idle" in the toolbar to have the app read the remaining photos while it is idle. Trailback talks only to 127.0.0.1, and without a model it works without these judgments. No cloud AI is connected.

## Backup

- Copy the whole library folder (`.trailback` or `.journeylibrary`) to back it up. Original photos are not included, so back up your original folders separately.
- If the drive with the originals is disconnected, previews, maps and notes are still shown. Originals are needed only to export a book at full quality.
- File → "Back Up Library…" saves a copy of the library (photo information and previews, not the originals).
- Trip → "Export Trip…" writes one trip to a file (extension `.journeytrip`, from the app's working name) with its records, previews and viewing copies of its photos, including their locations; File → "Import Trip…" adds such a file to a library. Share a trip file only with people you would show those photos and places to.
- PDFs and exported files are saved to ordinary folders outside the library.

## Known limitations

- The flat map fits about 165° of longitude on one screen. Trips that go more than halfway around the world open on the section with the most photos.
- Routes matched to roads and railways appear once the trip's route calculation has finished. Sections where map data could not be fetched or no matching road was found are dashed lines between photo locations; sections with no evidence are faint unconfirmed dashes. Train detection is an inference based on whether the photos at both ends are near a railway, whether the trip is possible in the time available, and whether the photo scenes show a train or a station.
- The offline map is not included with the app. You can build one from an OpenStreetMap `.osm.pbf` file with `swift run JourneyTool build-road-store --planet <file>` (requires osmium). This developer tool reports its progress and errors in Korean only.
- For trips with almost no location data, only photos by date are shown and no route is drawn.
- Times are corrected photo by photo. Trailback does not calculate and suggest a camera clock offset.
- A book holds at most 40 photos per day. Photos whose original drive is disconnected are left out; turn on "Use Low-Resolution Previews When Originals Are Missing" in the Make Book window to use previews instead.
- Trip planning is not in this release. Recording during a trip and the iPhone companion app have been removed. Region-specific rail, ferry and flight tools and AI place-name suggestions have been taken off the screen; only their code remains.

## After 1.0

What was left out of 1.0 and what comes next. Where code or stored data remains, it has been taken off the screen.

- Importing from the Photos app (iCloud Photos) library, and videos — the first item for 1.1
- Region-specific rail, ferry and bus data and timetable matching, in-flight photo location interpolation, boarding pass reading
- AI place and activity name suggestions and semantic search (the current local AI is an advanced option that only reads scenes)
- A screen that compares conflicting camera clocks (for now, only changing each photo's time)
- Arranging panels by dragging, collecting links and bookmarks
- Trip planning
- A Windows version (after Mac 1.0)

## Development

- Tests use only synthetic data. Real photo folders are never used as test data and are never added to the repository.
- Run all tests with `swift test`. CI runs `swift test --disable-sandbox --experimental-maximum-parallelization-width 3`.
- The build script and the time zone data scripts are described in [script/README.md](script/README.md).

## License

The code is under the MIT License ([LICENSE](LICENSE)). Anyone may use, modify and redistribute it. Sources and terms for the bundled fonts, time zone boundaries and airport data, and for OpenStreetMap data (© OpenStreetMap contributors, ODbL), are in [docs/DATA_SOURCES.md](docs/DATA_SOURCES.md).
