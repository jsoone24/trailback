# Trailback user guide

[README](../README.md) · [한국어](GUIDE.ko.md)

This guide uses the Mac app. On Windows and Linux, press Ctrl where you see ⌘. Other differences are in [Trailback on Windows and Linux](WINDOWS_LINUX.md#differences-from-the-mac-app).

- [Add photos](#add-photos)
- [Create a trip](#create-a-trip)
- [Read the map](#read-the-map)
- [Correct a route](#correct-a-route)
- [Correct a photo's time or location](#correct-a-photos-time-or-location)
- [Write a journal](#write-a-journal)
- [Make a book](#make-a-book)
- [Back up and share](#back-up-and-share)
- [How Trailback estimates times and locations](#how-trailback-estimates-times-and-locations)
- [Maps and place names](#maps-and-place-names)
- [Read photo scenes with local AI](#read-photo-scenes-with-local-ai)
- [Known limitations](#known-limitations)

## Add photos

Click **Add Photo Folder…** in the sidebar. Trailback reads JPEG, HEIC/HEIF, PNG and TIFF files, and the camera RAW files that macOS can open: Canon CR2/CR3, Nikon NEF, Sony ARW, Fujifilm RAF, Olympus ORF, Panasonic RW2, Pentax PEF, DNG and others. It doesn't import videos.

When you add photos to the folder later, Control-click it in the sidebar and choose **Import New Photos**.

## Create a trip

Click **New Trip…** in the sidebar, or press ⌘N. Trailback suggests dates and photos from the pictures that aren't in a trip yet. If every photo is already in a trip, the new trip starts empty.

A library can hold many trips. Click one in the sidebar to open it.

## Read the map

The Trip Map shows the whole trip and the Day Map shows one day. To move between days, click the day strip and press ↑ or ↓.

| Line | Meaning |
|---|---|
| Solid | A recorded location track, or a route you confirmed or saved |
| Short dashes | A route estimated from photo locations and roads. Fast long-distance travel appears as a flight arc. |
| Faint dashes | Two places joined without evidence of the route between them |

## Correct a route

Click **Find Routes Again** once for a new trip. After that, Trailback recalculates when you add or correct photos. The status line tells you if you need to click it again.

Click a line on the Day Map to jump to its row in the itinerary, which shows the time, start, destination and distance.

- To change how you traveled, click the icon on the left of the row.
- To draw the path yourself, choose **Trip → Draw Route**.

Trailback saves each change right away and leaves the other legs alone.

## Correct a photo's time or location

Open **Photo Options** on the photo and choose **Change Time**, **Move Location on Map**, **Move in Itinerary** or **Remove from Trip**. Trailback stores the correction in the library and doesn't touch the original file.

You can also change a photo's time, move its location or remove it from the **Trip** menu, along with the actions under the **Edit Trip** button.

## Write a journal

Point between two rows of the itinerary and click the **Text** button that appears. To continue a saved entry, click it once. Entries save when you pause, or when you press ⌘S.

To put photos in a group of their own, choose **Photo Options → Start New Group Here**.

## Make a book

Click **Make Book** in the toolbar or press ⇧⌘E, then choose **This Day Only** or **Whole Trip**. Trailback creates a PDF with a chapter for each day that has photos. Each chapter ends with a map of the day and the map attribution.

A day can have up to 40 photos in the book. If there are more, Trailback picks 40 spread evenly across the day.

Photos on a disconnected drive are left out. To use their previews instead, turn on **Use Low-Resolution Previews When Originals Are Missing** in the Make Book window.

## Back up and share

- To back up a library, copy its whole folder (`.trailback` or `.journeylibrary`), or choose **File → Back Up Library…**. Neither includes your original photos, so back those up separately.
- To share one trip, choose **Trip → Export Trip…**. The `.journeytrip` file contains the trip's records, previews and viewing copies of its photos, including their locations. Send it only to people you'd show those photos and places to.
- To open a trip file someone sent you, choose **File → Import Trip…**.

If the drive with your originals is disconnected, you can still see previews, maps and notes. You need the originals only to make a book at full quality. PDFs and exported trips are saved outside the library, in a folder you can open as usual.

Libraries made before the app was renamed (`.journeylibrary`) still open.

## How Trailback estimates times and locations

Your corrections always take priority over estimates, and you can undo an estimate.

- **No time zone in the photo.** Older phones and cameras often don't record one. Trailback uses the time zone of the photo closest in time from the same trip. If there isn't one, it uses the trip's time zone.
- **Coordinates of (0, 0).** Trailback treats the photo as having no location.
- **A place you couldn't have reached.** If there wasn't time to get there and back between the photos before and after, Trailback leaves the photo out of the route. It appears in its photo group under "Photos left off the map route".
- **An imprecise location.** Photos with a recorded error of more than 1 km appear at the end of the day under "Photos not on the map route".

Photos left out of the route often came from someone else, or still carry the departure location after a flight.

## Maps and place names

The app doesn't include an offline map. By default it downloads the road and place data each trip needs from GitHub Releases. [Privacy](../README.md#privacy) explains what those requests reveal, and [Map downloads and storage](MAP_DOWNLOADS.md) lists their size.

If no offline map is connected, **Find Routes Again** or **Trip → Download Maps…** may ask whether to contact OpenStreetMap's public server, Overpass (`overpass-api.de`). Choose **Send and Find Routes** or **Find Routes Without Sending**. Trailback doesn't contact Overpass when it recalculates by itself, or when the road pack already covers the route.

Place search uses offline place data and the places saved in the trip. On a Mac, trips approved for Apple search in an earlier version also search Apple Maps.

Area names on photo groups and day headings come from OpenStreetMap data on your computer or the place pack. Trailback doesn't ask Apple for them or use machine translation. In English it looks for an English name, then the local one. In Korean it looks for Korean, English and then the local name. Photo groups also show the local name if it's different. If there's no name nearby, the label stays blank.

You can build your own offline map from an OpenStreetMap `.osm.pbf` file. This developer tool needs osmium and shows its progress and errors in Korean only:

```sh
swift run JourneyTool build-road-store --planet <file>
```

## Read photo scenes with local AI

Trailback can use an image model such as Gemma in Ollama to tell train travel from road travel. This is off on a new install, and the app works without it.

Turn it on under **AI on This Mac (Advanced)** in Settings (⌘,). **Find Routes Again** then reads the photos at both ends of a move and looks for scenes such as the inside of a train, an airport or a street. To have the app read the other photos while it's idle, turn on **Read Photos When Idle** in the toolbar.

Trailback talks to the model only at 127.0.0.1. It doesn't connect to any cloud AI.

## Known limitations

[Windows and Linux](WINDOWS_LINUX.md#known-limitations) have some limitations of their own.

- The flat map fits about 165° of longitude on one screen. A trip that goes more than halfway around the world opens on the part with the most photos.
- Routes along roads and railways appear once Trailback finishes calculating the trip. Where it couldn't get map data or find a matching road, it draws a dashed line between photos.
- Train travel is a guess. It depends on whether the photos at both ends are near a railway, whether a train could make the trip in that time, and whether the photos show a train or a station.
- A trip with almost no location data shows photos by date, without a route.
- You correct times one photo at a time. Trailback doesn't detect that a camera clock was off.

### Not in this version

Trip recording and the iPhone companion app were removed. Some code for the features below remains, but the app doesn't show them:

- Import from the Photos app (iCloud Photos), and videos. This is first in line for 1.1.
- Regional rail, ferry and bus data with timetables, locations for photos taken in flight, and boarding pass reading
- AI suggestions for place and activity names, and search by meaning
- A screen for comparing camera clocks that disagree
- Panels you can drag into place, and saved links and bookmarks
- Trip planning
