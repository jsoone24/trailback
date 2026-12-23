# Data sources and licenses

Trailback processes photos, capture times and journal entries on your Mac. Map requests can reveal parts of your trip. By default, Trailback uses Apple MapKit for map backgrounds and downloads missing road and place data from GitHub Releases. It contacts the public Overpass server only with your consent for that run. These requests do not upload your photos, evidence files or journal entries. No cloud AI service is connected.

This page describes the Mac app. On Windows and Linux the map background and the book's map pictures come from [OpenFreeMap](https://openfreemap.org) (map data © OpenStreetMap contributors, ODbL) instead of Apple MapKit, and nothing is sent to Apple. The rest applies to all three.

## OpenStreetMap area download

Route finding first takes the roads, railways and ferries each area needs from the offline map on this Mac, when one is connected. Areas the offline map lacks may be asked of OpenStreetMap's public Overpass server (`https://overpass-api.de/api/interpreter`) only while the setting “Download from the Internet When Missing from the Offline Map” (on by default) allows it, and only for a whole-trip “Find Routes Again” or Trip → Download Maps… after the user has agreed to send for that run. A recalculation the app starts on its own, for example after photos are added, and a recalculation of one day never contact the public server; legs without map data are drawn as straight lines between photos in time order. `OpenStreetMapAreas` builds the request: for each hop between two consecutive trusted positions it pads a latitude/longitude rectangle by 400 m (every street, hops up to 5 km) or 1.5 km (rail and main roads, faster or longer hops up to 200 km), merges overlapping rectangles, and POSTs only those rectangles in an Overpass query with a generic `User-Agent`, over an ephemeral session without cookies. No photo, capture time, name, note or individual position is sent, but the rectangles are tight enough that the server learns roughly where the trip went, and it sees this Mac's IP address. Answers are kept as retained datasets inside the library, and a rectangle already answered is not asked for again. Settings show this under “Offline Map (OpenStreetMap)”, where automatically downloaded areas can be deleted and internet downloads turned off. Data © OpenStreetMap contributors, ODbL.

**Prebuilt road and place packs.** By default, Trailback automatically downloads the parts of the OpenStreetMap road and place packs it needs from [GitHub Releases](https://github.com/jsoone24/trailback/releases). GitHub and its download servers can see your IP address, the requested file names and byte ranges. These requests can reveal the approximate area you visited and the languages you use. To stop automatic pack downloads, turn off **Download from the Internet When Missing from the Offline Map** in Settings. This setting does not control Apple MapKit.

## Apple MapKit

Apple directions (MKDirections) and Apple area names (CLGeocoder) are removed: walking, driving and cycling routes are found only on the OpenStreetMap road data above, and the area names on photo groups and day headers come only from OpenStreetMap place data (the offline place store or the place pack). The settings toggle for Apple directions and the library's `AreaNames.json` are no longer used. MapKit remains for three things: the map background, map search (`MKLocalSearch`, which sends the typed text and the visible map area, only on a trip the user approved for Apple in an earlier build; other trips search only the offline place data and the trip's own places), and the book's map pictures (`MKMapSnapshotter`, which asks Apple for the map tiles of each day's area). No photo, capture time, journal text or route coordinate list is sent for these.

## Offline worldwide timezone boundaries

`Sources/Journey/Resources/TimeZones` contains an indexed derivative of timezone-boundary-builder 2026f, with oceans and post-1970 zone equivalence. Data is OpenStreetMap-derived ODbL 1.0, independently of the generator's MIT license. Upstream data license, NOTICE, version/source URL and SHA-256 manifest are retained beside the asset. Trailback's generator retains every polygon vertex/hole at one-microdegree precision (at most about 0.08 m rounding displacement), without vertex simplification; delta encoding reduces size. Lookup keeps 25 m or the supplied larger location uncertainty near boundaries. Reproduce with `script/build_timezone_index.py` on the manifest's source zip, then `script/compress_timezone_index.swift`. The compressed app asset is 26,937,022 bytes; first lookup can create a 57,945,374-byte memory-mapped temporary cache. Together these two files occupy about 84.9 MB (81.0 MiB) before filesystem compression. The app includes the same worldwide index once; travel to another country does not trigger another boundary download. Geographic lookup infers display timezone; it never establishes an unknown camera recording timezone or rewrites timestamps. Polygon boundaries are approximate public geographic data; ambiguous border/conflicting simultaneous locations stay unresolved. Source: https://github.com/evansiroky/timezone-boundary-builder .

## Optional public RAW sample for the demo tool

Nothing in this section is bundled, downloaded by the app or used by `swift test`. The developer command `JourneyTool make-demo <new directory> [RAF file]` builds a demo library from generated images; given a RAW file as the optional last argument it also imports that file, to show a real camera RAW being decoded and paired with a rendered JPEG. Any RAW file you have the right to use works. The sample used during development was:

- Repository: https://raw.pixls.us/ (licenses are per file; check the entry you download).
- Sample ID 2883: Fujifilm X-A2, 12-bit uncompressed RAF, contributed 2018-12-02, marked CC0-1.0 in the repository.
- File: https://raw.pixls.us/getfile.php/2883/nice/Fujifilm%20-%20X-A2%20-%2012bit%2012bit%20uncompressed%20%283%3A2%29.RAF
- SHA-256: `58ad687b23138c3c49ebeb6c1f80daf13185349be364b947e2bf27e39a462d2f`.

The demo tool then writes a JPEG made from the RAW file's embedded thumbnail next to it, to exercise RAW/JPEG pairing. That JPEG is a derivative of the sample, not a second camera capture.

All procedural demo images and GPS tracks in this repository are synthetic. They prove deterministic behavior on known inputs, not historical travel facts.

## Offline road-network foundation

Unit routing tests use authored **synthetic OSM-format XML**. No real road or rail network dataset is bundled in the application; no OpenStreetMap geometry ships with it. The reader/router supports a conservative subset of OSM tagging. The native importer requires an explicit source declaration; OpenStreetMap datasets retain contributor attribution and the copyright/ODbL URL. Reviewed GeoJSON includes attribution, optional license URL and the retained network SHA-256. Synthetic fixtures are explicitly declared as such.

Primary technical references consulted:

- [OSM XML](https://wiki.openstreetmap.org/wiki/OSM_XML): node coordinates, ordered way references and relation members.
- [Turn restrictions](https://wiki.openstreetmap.org/wiki/Relation:restriction): from/via/to relations and permitted/forbidden turns. The current engine supports node-via relations and conservatively excludes ways implicated in unsupported applicable relations.
- [Routing tags overview](https://wiki.openstreetmap.org/wiki/OSM_tags_for_routing): access and direction conventions; its proposed-usage section is guidance, not a complete routing-engine specification. Trailback's profile assumptions/limitations are explicit in route candidates.
- [OpenStreetMap copyright/license](https://www.openstreetmap.org/copyright): ODbL data license and contributor attribution; this does not imply authorization to use a tile/geocoding service. The OSM network importer reads local files and does not call an OSM tile/geocoding service; the automatic Overpass area download above is the app's only OSM network request. The retrospective’s separate Apple MapKit background is described above.

When checking the router against public OpenStreetMap data, use a provider that permits read-only queries and keep the query, date, SHA-256 and license with the result. [OSMF API policy](https://operations.osmfoundation.org/policies/api/) reserves the editing API for editing; [Overpass public-instance guidance](https://dev.overpass-api.de/overpass-doc/en/preface/commons.html) describes read-only usage limits. When the app itself downloads trip areas is described under "OpenStreetMap area download".

## GTFS schedule foundation

Primary specification: [GTFS Schedule Reference](https://gtfs.org/documentation/schedule/reference/), consulted 2026-10-30. Service dates, agency time zones, time values beyond 24:00 and shape distance refer to scheduled service, not evidence of actual boarding or historical operation. Individual feeds require their own provenance/license and date coverage; no public feed is bundled.

## Flight evidence and historical-provider boundary

Worldwide airport context uses the current OurAirports public catalog: https://ourairports.com/data/ . The publisher declares Public Domain and no accuracy/fitness guarantee. The app resource retains 6,146 large, medium and scheduled-service small airports (1,133,447 bytes), with a manifest of version, retrieval date, source and asset SHA-256, and a NOTICE. Proximity plus displacement/time produces an unreviewed air-travel candidate, not proof of airport entry, flight number, boarding or exact flight times. This catalog supplies no historical trajectories.

Flight demos/documents/GPX are authored synthetic fixtures, not airline records. User-selected local documents are preserved as opaque bytes with manually declared identity/time/coordinates; imported GPX samples alone do not establish an aircraft. No historical flight provider or account is bundled or silently contacted.

OpenSky was evaluated as one candidate on 2026-10-30 using its [official terms](https://opensky-network.org/about/terms-of-use) and [official REST reference](https://openskynetwork.github.io/opensky-api/rest.html). The terms require a previous written license for operational REST integration into a product/service/automated system. The REST track endpoint is experimental and documents a 30-day historical limit; authentication uses OAuth2 client credentials. This evaluation fetched only public documentation, no aircraft data, credentials, account registration or agreement. An OpenSky adapter is therefore not enabled; this is a provider-specific licensing/availability limit, not a claim that every historical source is unavailable. Explicitly imported lawful local tracks remain supported; missing data remains inferred/unknown. Check each future provider's current rights and temporal coverage before implementing requests.

## Airfield centerlines (not bundled)

No airfield data ships with the app. `AirfieldReference` in `Sources/JourneyCore/Transit` can read runway, taxiway and taxilane centerlines for one airport as reference lines for a route drawn by hand; they are never input to automatic routing, and aircraft taxiing is recognised from photo times and positions alone. The loader in `Sources/Journey/Support/AirportResource.swift` looks for `Airports/AirfieldReference.json` and `Airports/AirfieldManifest.json` in the app's resources and treats their absence as "no reference"; this release has no control that shows the lines. No extraction script is included in this repository. To build with an extract, produce both files from OpenStreetMap data, place them in `Sources/Journey/Resources/Airports`, and add the ODbL attribution (© OpenStreetMap contributors, https://www.openstreetmap.org/copyright) to that folder's `NOTICE.txt`. Such centerlines are neither historical aircraft tracks nor navigational guidance.

## Pretendard typography

App-owned Korean/Latin text uses Pretendard. The app bundles unmodified Regular, Medium, SemiBold and Bold OTFs from [official v1.3.9 static files](https://github.com/orioncactus/pretendard/tree/v1.3.9/packages/pretendard/dist/public/static), with the upstream SIL OFL 1.1 in `Sources/Journey/Resources/Fonts/OFL.txt`. Per-file origins/hashes are in that folder's README. Fonts register only for the Trailback process; no global installation or runtime CDN. macOS-owned menus/panels retain system typography.

## Local Gemma 4 12B

The optional local scene reading was developed against the official [Ollama gemma4:12b](https://ollama.com/library/gemma4:12b). Its registry page lists Apache 2.0; weights and license remain managed by the user's own Ollama installation, outside this source repository. No model weights, third-party application assets or provider credentials are included in this repository. The app talks to Ollama on 127.0.0.1 only and works without a model. Model output is a candidate for review, not an established fact about a photo.
