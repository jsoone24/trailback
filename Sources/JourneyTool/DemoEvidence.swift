import Foundation

/// Ground truth is intentionally synthetic and independent of imported user history.
enum DemoEvidence {
    static func write(to root: URL) throws {
        let gpx = """
        <?xml version="1.0"?><gpx version="1.1" creator="Journey synthetic fixture"><trk><name>Synthetic GPS reference</name><trkseg>
        <trkpt lat="37.000" lon="127.000"><time>2026-06-14T00:00:00Z</time></trkpt>
        <trkpt lat="37.002" lon="127.002"><time>2026-06-14T00:04:00Z</time></trkpt>
        </trkseg><trkseg><trkpt lat="37.010" lon="127.010"><time>2026-06-14T00:10:00Z</time></trkpt></trkseg></trk></gpx>
        """
        try Data(gpx.utf8).write(to: root.appendingPathComponent("Synthetic-track.gpx"), options: .withoutOverwriting)
        let formatter = ISO8601DateFormatter()
        let start = Date(timeIntervalSince1970: 1_781_395_200)
        let stops: [(Double, Double)] = [(0, 0), (300, 0.0001), (600, 0), (660, 0.0012), (720, 0.0024), (780, 0.0144), (840, 0.0264), (1140, 0.0265), (1200, 0.0264)]
        let track = stops.map { "<trkpt lat='37' lon='\(127 + $0.1)'><time>\(formatter.string(from: start.addingTimeInterval($0.0)))</time></trkpt>" }.joined()
        let journey = "<gpx version='1.1' creator='Journey synthetic fixture'><trk><trkseg>\(track)</trkseg><trkseg><trkpt lat='37' lon='127.04'><time>2026-06-14T01:00:00Z</time></trkpt></trkseg></trk></gpx>"
        try Data(journey.utf8).write(to: root.appendingPathComponent("Synthetic-journey.gpx"), options: .withoutOverwriting)
        let timeline = #"{"locations":[{"timestampMs":"1781395200000","latitudeE7":370000000,"longitudeE7":1270000000,"accuracy":10},{"timestampMs":"1781395440000","latitudeE7":370020000,"longitudeE7":1270020000,"accuracy":10}]}"#
        try Data(timeline.utf8).write(to: root.appendingPathComponent("Synthetic-timeline.json"), options: .withoutOverwriting)
        let semantic = #"{"semanticSegments":[{"startTime":"2026-06-14T09:00:00+09:00","endTime":"2026-06-14T09:15:00+09:00","visit":{"topCandidate":{"semanticType":"SYNTHETIC_PLACE","probability":"0.83","placeLocation":{"latLng":"geo:37,127"}}}},{"startTime":"2026-06-14T09:15:00+09:00","endTime":"2026-06-14T09:30:00+09:00","activity":{"start":{"latLng":"geo:37,127"},"end":{"latLng":"geo:37.01,127.01"},"topCandidate":{"type":"IN_PASSENGER_VEHICLE","probability":0.7}}}]}"#
        try Data(semantic.utf8).write(to: root.appendingPathComponent("Synthetic-semantic.json"), options: .withoutOverwriting)
        let truth = """
        Synthetic fixture, not a real journey.
        Camera-0 is recorded at 09:00 +09:00, two minutes slow. Phone-GPS is the same procedural scene recorded at 09:02 +09:00.
        Align Camera-0 to Phone-GPS: +120 seconds => 2026-06-14T00:02:00Z.
        Held-out expected location: approximately 37.001,127.001 (spherical interpolation differs by well below 1 metre).
        Camera-1 +120s brackets within segment 1; Camera-2 +120s matches its endpoint.
        Camera-3 +120s is 00:05Z, between distinct track segments: automatic interpolation must return unknown.
        RAW/JPEG sample, if included, is a separate public 2016 decoder fixture and has no supported trip timezone/GPS.
        Synthetic-journey.gpx is a separate stay/movement fixture: two stationary clusters, slow then faster displacement, and a later disconnected track segment. Mode labels remain alternatives, and no transport-network geometry is supplied.
        Synthetic-semantic.json contains a provider-interpreted visit and activity, with no raw GPS samples. These must stay separate from observed stays/movements and cannot drive automatic geotag interpolation.
        """
        try Data(truth.utf8).write(to: root.appendingPathComponent("GROUND_TRUTH.txt"), options: .withoutOverwriting)
    }
}
