# Map downloads and storage

[Privacy settings](../README.md#privacy) · [한국어](MAP_DOWNLOADS.ko.md)

Trailback copies available map data into the trip library first. If automatic
downloads are on, it requests missing pieces from [GitHub Releases](https://github.com/jsoone24/trailback/releases)
in 64 KiB ranges. Each piece is checked against its hash. The requests omit
photos, coordinates, timestamps, names and notes, but the requested files and
byte ranges can still show roughly which area you visited.

## How much data does a trip use?

The worldwide road, rail and ferry pack is about 25 GB. Trailback downloads
an index of about 7 MB once, then fetches the pieces along the route. In tests,
a week in one city used 11–30 MB. A drive of about 1,500 km used 49–119 MB.

The place pack is about 985 MB and covers 34 languages. Trailback fetches names
for the languages you use. A simulated week in a city and its outskirts used
4.5 MB with the earlier 413 MB pack. Train and bus line names and the place
search index require separate local data.

## Cache and retries

On a Mac, Trailback stores the pieces under `~/Library/Caches/com.trailback.app/`.

| Data | Folder | Cache limit | If a download fails |
|---|---|---:|---|
| Roads | `RoadPack` | 512 MiB | The map connects photo locations with straight lines. |
| Places | `PlacePack` | 128 MiB | Existing names stay in the library. |

The road index must match the hash in [HostedRoadPackClient.swift](../Sources/JourneyCore/Routing/HostedRoadPackClient.swift).
The road cache evicts the least recently used pieces first. After a failed
request, the client waits five minutes before contacting that host again.
A later route calculation can retry the download. Deleting an area in
**Offline Map → Automatically Downloaded Areas** also clears its cached pieces.
