import Foundation
import JourneyCore

/// Authored local development data; neither an airline record nor a real personal journey.
enum DemoFlight {
    static func prepare(root: URL, library: LibrarySession) async throws {
        let ticket = root.appendingPathComponent("Synthetic-ticket.txt")
        let declaration = "AUTHORED SYNTHETIC FIXTURE ONLY\nTEST001, Synthetic A to Synthetic B, 2026-06-14 00:00Z to 00:11Z.\nThis document is not a booking, boarding pass or real flight record. Coordinates and times are manually declared for development.\n"
        try Data(declaration.utf8).write(to: ticket, options: .withoutOverwriting)
        let track = root.appendingPathComponent("Synthetic-flight-track.gpx")
        let gpx = "<gpx><trk><trkseg><trkpt lat='10' lon='20'><time>2026-06-14T00:00:00Z</time></trkpt><trkpt lat='10' lon='20.1'><time>2026-06-14T00:01:00Z</time></trkpt><trkpt lat='10' lon='20.9'><time>2026-06-14T00:10:00Z</time></trkpt><trkpt lat='10' lon='21'><time>2026-06-14T00:11:00Z</time></trkpt></trkseg></trk></gpx>"
        try Data(gpx.utf8).write(to: track, options: .withoutOverwriting)
        let source = try await library.importEvidence(at: track)
        let start = Date(timeIntervalSince1970: 1_781_395_200)
        let trip = try await library.saveTrip(title: "Synthetic flight evidence", start: start, end: start.addingTimeInterval(7200), timeZoneID: "UTC", photoIDs: try await library.snapshot().photos.map(\.id), evidenceSourceIDs: [source.id])
        _ = try await library.analyzeTrip(tripID: trip.trip.id)
        let annotation = FlightEvidenceAnnotation(label: "TEST001 - synthetic declaration", departure: start, arrival: start.addingTimeInterval(660),
            from: try GeoCoordinate(latitude: 10, longitude: 20), to: try GeoCoordinate(latitude: 10, longitude: 21), attribution: "Authored fixture; manually transcribed coordinates and UTC times; no actual operation")
        let evidence = try await library.importFlightEvidence(at: ticket, tripID: trip.trip.id, annotation: annotation)
        let fallback = try await library.proposeFlightRoute(tripID: trip.trip.id, evidenceID: evidence.id, kind: .greatCircleFallback)
        let samples = try await library.proposeFlightRoute(tripID: trip.trip.id, evidenceID: evidence.id, kind: .recordedTrackSamples)
        try Data("Authored synthetic flight: user-transcribed TEST001 declaration; four reported GPX points, 00:00/00:01 and 00:10/00:11 UTC. Default 120 s maximum gap preserves two sample parts and one 540 s unknown gap. The separate 129-point great-circle is inferred, not a flown path. Neither result is reviewed automatically. Photo markers belong to the procedural archive fixture and are not evidence of this aircraft.\n".utf8).write(to: root.appendingPathComponent("FLIGHT_GROUND_TRUTH.txt"), options: .withoutOverwriting)
        print("Flight evidence: \(evidence.id.uuidString)")
        print("Fallback proposal: \(fallback.id.uuidString)")
        print("Sample proposal: \(samples.id.uuidString)")
    }
}
