import Foundation
import Testing

@testable import JourneyCore

/// Readings a device wrote without a fresh position: the same exact coordinate it recorded earlier,
/// or the departure's place carried far into a flight. Synthetic places and times only.
struct UnrefreshedReadingTests {
    static let start = Date(timeIntervalSince1970: 1_781_395_200) // 2026-06-14 00:00 UTC
    static let origin = (latitude: -10.50, longitude: 21.50)
    static let metresPerDegreeLatitude = 111_195.0
    static var metresPerDegreeLongitude: Double { metresPerDegreeLatitude * cos(origin.latitude * .pi / 180) }

    /// A reading `north` and `east` metres from the origin, taken `seconds` after the start, its fix stamped at `fix`.
    struct Reading {
        let seconds: Int
        let north: Double, east: Double
        var fix: Int? = nil
        var camera = "Phone"
        var error: Double? = nil
        var latitude: Double { origin.latitude + north / metresPerDegreeLatitude }
        var longitude: Double { origin.longitude + east / metresPerDegreeLongitude }
    }

    static func wall(_ seconds: Int) -> String {
        let date = start.addingTimeInterval(TimeInterval(seconds))
        var calendar = Calendar(identifier: .gregorian); calendar.timeZone = .gmt
        let parts = calendar.dateComponents([.year, .month, .day, .hour, .minute, .second], from: date)
        return String(format: "%04d:%02d:%02d %02d:%02d:%02d", parts.year!, parts.month!, parts.day!, parts.hour!, parts.minute!, parts.second!)
    }

    static func id(_ index: Int) -> UUID { UUID(uuidString: String(format: "00000000-0000-0000-0000-%012d", index))! }

    static func records(_ readings: [Reading]) -> [PhotoRecord] {
        readings.enumerated().map { index, reading in
            var metadata = PhotoMetadata(capturedAt: wall(reading.seconds), timezoneOffset: "+00:00", camera: reading.camera, lens: nil,
                width: 1, height: 1, orientation: 1, latitude: reading.latitude, longitude: reading.longitude)
            metadata.horizontalPositioningErrorMeters = reading.error
            metadata.gpsTimestamp = reading.fix.map(wall)
            return PhotoRecord(id: id(index + 1), sourceID: id(9_999), relativePath: "Synthetic-\(index).jpg",
                fingerprint: FileFingerprint(bytes: 1, modified: .distantPast), metadata: metadata, previewIssue: nil, contentDigest: nil)
        }
    }

    static func moments(_ records: [PhotoRecord]) throws -> [TripPhotoMoment] {
        try records.map { record in
            let time = try #require(try CameraClock.resolve(record.metadata, parameters: nil).corrected)
            let coordinate = try GeoCoordinate(latitude: record.metadata.latitude!, longitude: record.metadata.longitude!)
            return TripPhotoMoment(photoID: record.id, time: time, coordinate: coordinate, locationBasis: .embedded,
                clockRevisionID: nil, locationRevisionID: nil, manualAnchor: nil)
        }
    }

    /// A morning by a river landing (H), out on the water in the afternoon: two photos at 13:45 carry
    /// the landing's exact coordinate again, their fix stamped 20 s after a fix 1 km away.
    static let paddle: [Reading] = [
        .init(seconds: 0, north: 0, east: 0, fix: -5),
        .init(seconds: 206, north: -525, east: 700, fix: 203),
        .init(seconds: 242, north: 0, east: 0, fix: 236),
        .init(seconds: 258, north: 0, east: 0, fix: 236),
        .init(seconds: 2_371, north: 0, east: 0, fix: 2_367),
        .init(seconds: 2_379, north: -525, east: -880, fix: 2_373),
        .init(seconds: 6_467, north: -525, east: 700, fix: 6_435),
        .init(seconds: 6_488, north: -930, east: -940, fix: 6_485),
        .init(seconds: 6_759, north: -960, east: -1_000, fix: 6_756),
        .init(seconds: 8_973, north: -525, east: -940, fix: 8_970),
        .init(seconds: 8_974, north: -525, east: -940, fix: 8_970),
        .init(seconds: 9_069, north: 0, east: 0, fix: 8_990),
        .init(seconds: 9_076, north: 0, east: 0, fix: 8_990),
        .init(seconds: 9_712, north: -895, east: -320, fix: 9_711),
        .init(seconds: 9_947, north: -1_530, east: 170, fix: 9_936),
        .init(seconds: 9_992, north: -1_540, east: 175, fix: 9_980),
    ]

    /// A long flight: the second phone at the gate, then rough guesses of the gate while in the air; the
    /// other phone's photo hours after take-off still says the gate, 25 minutes before the second phone's
    /// first photo 5,000 km on at the arrival. The other phone's own next photo is there too.
    static let flight: [Reading] = [
        .init(seconds: -1_800, north: 0, east: 0, error: 10),
        .init(seconds: 0, north: 20, east: 10, camera: "Phone B", error: 35),
        .init(seconds: 600, north: 25, east: 5, camera: "Phone B", error: 35),
        .init(seconds: 1_500, north: -30, east: 20, camera: "Phone B", error: 970),
        .init(seconds: 5_400, north: -30, east: 20, camera: "Phone B", error: 1_012),
        .init(seconds: 9_000, north: -30, east: 20, camera: "Phone B", error: 1_012),
        .init(seconds: 19_500, north: 15, east: 12, error: 9),
        .init(seconds: 21_000, north: 5_000_000, east: 0, camera: "Phone B", error: 45),
        .init(seconds: 21_300, north: 5_000_020, east: 20, camera: "Phone B", error: 35),
        .init(seconds: 22_000, north: 5_000_100, east: 50, camera: "Phone B", error: 35),
        .init(seconds: 24_000, north: 5_000_080, east: 40, error: 8),
    ]

    func trip(_ records: [PhotoRecord]) -> TravelTrip {
        TravelTrip(id: Self.id(8_888), title: "Synthetic", start: Self.start.addingTimeInterval(-86_400),
            end: Self.start.addingTimeInterval(3 * 86_400), timeZoneID: "UTC", photoIDs: records.map(\.id), evidenceSourceIDs: [])
    }

    static func fixes(_ readings: [Reading], fixTimes: Bool = true) throws -> [PhotoFixFusion.Fix] {
        let records = Self.records(readings)
        return try zip(records, try moments(records)).map { record, moment in
            .init(id: record.id, time: try #require(moment.time), coordinate: try #require(moment.coordinate), camera: record.metadata.camera ?? "",
                accuracyMeters: record.metadata.horizontalPositioningErrorMeters,
                fixTime: fixTimes ? PhotoFixFusion.gpsTime(record.metadata.gpsTimestamp) : nil)
        }
    }

    /// On the water at 13:45 two photos carry the landing's exact coordinate from the morning, their fix
    /// 20 s after one a kilometre away: set aside and placed between the readings around them. The
    /// morning's photos at the landing keep their place, and so do the 13:45 photos when the fix times
    /// are not known (by the photos' own moments the step is a paddle).
    @Test func aPlaceTheDeviceHadLeftWrittenAgainIsSetAside() throws {
        let fixes = try Self.fixes(Self.paddle)
        let held = PhotoFixFusion.unrefreshedFixes(fixes)
        let ids = Set(held.map(\.id))
        #expect(ids.isSuperset(of: [fixes[11].id, fixes[12].id]))
        // The landing's last morning photo, six seconds of fix time before one a kilometre on, is the other.
        #expect(ids == [fixes[4].id, fixes[11].id, fixes[12].id])
        let late = try #require(held.first { $0.id == fixes[11].id })
        #expect(late.before == fixes[10].id && late.after == fixes[13].id && late.offsetMeters > 500)
        #expect(GeoMath.distance(late.estimate, fixes[10].coordinate) < 400)
        // A camera whose clock was read seven hours off lags every stamp alike: the stamps still tell.
        let shifted = fixes.map { PhotoFixFusion.Fix(id: $0.id, time: $0.time.addingTimeInterval(7 * 3600), coordinate: $0.coordinate,
            camera: $0.camera, accuracyMeters: $0.accuracyMeters, fixTime: $0.fixTime) }
        #expect(Set(PhotoFixFusion.unrefreshedFixes(shifted).map(\.id)) == ids)
        let byMoments = try Self.fixes(Self.paddle, fixTimes: false)
        let found = Set(PhotoFixFusion.unrefreshedFixes(byMoments).map(\.id))
        #expect(found.isDisjoint(with: [byMoments[11].id, byMoments[12].id]), "\(found.compactMap { id in byMoments.firstIndex { $0.id == id } })")
        // The route's own rules do not read it: the stored evidence is the same (`theStoredPhotoBundleIsTheSameAsBefore`).
        #expect(PhotoFixFusion.setAside(fixes).isDisjoint(with: [fixes[11].id, fixes[12].id]))
    }

    /// An exact repeat alone is no reason: back at the hotel's arc-second after a walk, or a repeat beside a
    /// reading that itself jumped there, or a step a road covers.
    @Test func anHonestReturnToTheSamePlaceKeepsItsPlace() throws {
        let walk: [Reading] = [
            .init(seconds: 0, north: 0, east: 0, fix: 0), .init(seconds: 600, north: 400, east: 0, fix: 600),
            .init(seconds: 1_200, north: 800, east: 300, fix: 1_200), .init(seconds: 1_800, north: 0, east: 0, fix: 1_800),
            .init(seconds: 2_400, north: -400, east: 0, fix: 2_400),
        ]
        #expect(PhotoFixFusion.unrefreshedFixes(try Self.fixes(walk)).isEmpty)
        // A reading 20 km off for a minute, between two at the old place: the far one is the odd one, not the repeat.
        let flicker: [Reading] = [
            .init(seconds: 0, north: 0, east: 0, fix: 0), .init(seconds: 60, north: 0, east: 0, fix: 60),
            .init(seconds: 120, north: -18_000, east: 10_000, fix: 120), .init(seconds: 400, north: 0, east: 0, fix: 400),
            .init(seconds: 460, north: -18_500, east: 10_000, fix: 460), .init(seconds: 520, north: 0, east: 20, fix: 520),
            .init(seconds: 9_000, north: 60_000, east: 0, fix: 9_000), .init(seconds: 9_100, north: 60_100, east: 0, fix: 9_100),
        ]
        #expect(PhotoFixFusion.unrefreshedFixes(try Self.fixes(flicker)).isEmpty)
        // Back to the same exact point by car, a kilometre in 40 s: a road covers that.
        let drive: [Reading] = [
            .init(seconds: 0, north: 0, east: 0, fix: 0), .init(seconds: 300, north: 1_000, east: 0, fix: 300),
            .init(seconds: 600, north: 1_000, east: 0, fix: 600), .init(seconds: 640, north: 0, east: 0, fix: 640),
            .init(seconds: 700, north: -500, east: 0, fix: 700),
        ]
        #expect(PhotoFixFusion.unrefreshedFixes(try Self.fixes(drive)).isEmpty)
    }

    /// On the map the set-aside photos stand at their estimate, and the photos the route's rules keep
    /// stand where they were recorded; a photo the owner kept as recorded stays.
    @Test func theMapPlacesThemBetweenTheGoodReadings() throws {
        let records = Self.records(Self.paddle)
        let moments = try Self.moments(records)
        let metadata = Dictionary(uniqueKeysWithValues: records.map { ($0.id, $0.metadata) })
        let placed = PhotoFixFusion.anchoredPlacements(moments) { metadata[$0] }
        let stale = records[11].id
        let placement = try #require(placed[stale])
        #expect(placement.from?.id == records[10].id && placement.to?.id == records[13].id)
        #expect(placed[records[2].id] == nil && placed[records[10].id] == nil)
        #expect(PhotoFixFusion.anchoredPlacements(moments, trusted: [stale]) { metadata[$0] }[stale] == nil)
        #expect(PhotoFixFusion.unplacedPhotos(moments) { metadata[$0] }.isEmpty)
    }

    /// Hours after take-off a phone's photo still says the gate, 25 minutes before the other phone's first
    /// photo 5,000 km on: no aircraft does that. It is set aside and stands on the flight, between the
    /// departure and the arrival; the photos at the gate before it keep their place.
    @Test func theGateCarriedIntoAFlightIsSetAside() throws {
        let fixes = try Self.fixes(Self.flight)
        let kept = fixes.filter { ($0.accuracyMeters ?? 0) <= PhotoFixFusion.coarseAccuracyMeters }
        let found = PhotoFixFusion.unrefreshedFixes(kept)
        #expect(found.map(\.id) == [fixes[6].id])
        let late = try #require(found.first)
        #expect(late.before == fixes[3].id && late.after == fixes[7].id && late.offsetMeters > 1_000_000)
        let records = Self.records(Self.flight)
        let metadata = Dictionary(uniqueKeysWithValues: records.map { ($0.id, $0.metadata) })
        let placed = try #require(PhotoFixFusion.anchoredPlacements(try Self.moments(records)) { metadata[$0] }[records[6].id])
        #expect(GeoMath.distance(placed.coordinate, fixes[6].coordinate) > 1_000_000 && placed.from?.id == fixes[3].id && placed.to?.id == fixes[7].id)
        #expect(placed.onFlightPath)
    }

    /// The second phone's rough guesses of the gate, written while the aircraft was in the air and placed by
    /// nothing else, stand on the flight line; a rough guess on the ground with no reading near it stays unplaced.
    @Test func roughGuessesOfTheGateInTheAirStandOnTheFlight() throws {
        let records = Self.records(Self.flight)
        let metadata = Dictionary(uniqueKeysWithValues: records.map { ($0.id, $0.metadata) })
        let placed = PhotoFixFusion.anchoredPlacements(try Self.moments(records)) { metadata[$0] }
        let fixes = try Self.fixes(Self.flight)
        for index in [4, 5] {
            let guess = try #require(placed[records[index].id])
            #expect(guess.onFlightPath && GeoMath.distance(guess.coordinate, fixes[index].coordinate) > 10_000)
        }
        // On the ground, hours from any reading: no flight, nothing to place it by.
        let ground: [Reading] = [
            .init(seconds: 0, north: 0, east: 0, error: 10), .init(seconds: 9_000, north: 30, east: 0, error: 1_500),
            .init(seconds: 20_000, north: 2_000, east: 0, error: 10), .init(seconds: 20_600, north: 2_400, east: 0, error: 10),
        ]
        let groundRecords = Self.records(ground)
        let groundMetadata = Dictionary(uniqueKeysWithValues: groundRecords.map { ($0.id, $0.metadata) })
        #expect(PhotoFixFusion.anchoredPlacements(try Self.moments(groundRecords)) { groundMetadata[$0] }[groundRecords[1].id] == nil)
    }

    /// The same jump said nothing when the held phone's own next photo is back at the gate (someone who
    /// stayed), when the journey comes back from the far place, or when the far photo repeats a place its
    /// device wrote before.
    @Test func aPhoneThatStayedBehindKeepsItsPlace() throws {
        var stayed = Self.flight
        stayed[10] = .init(seconds: 24_000, north: 10, east: 10, error: 8)
        let stayedFixes = try Self.fixes(stayed)
        #expect(PhotoFixFusion.unrefreshedFixes(stayedFixes.filter { ($0.accuracyMeters ?? 0) <= 1_000 }).isEmpty)
        var back = Self.flight
        back[9] = .init(seconds: 22_000, north: 0, east: 0, camera: "Phone B", error: 35)
        back[10] = .init(seconds: 24_000, north: 5, east: 5, camera: "Phone B", error: 35)
        back.append(.init(seconds: 30_000, north: 5_000_080, east: 40, error: 8))
        #expect(PhotoFixFusion.unrefreshedFixes(try Self.fixes(back).filter { ($0.accuracyMeters ?? 0) <= 1_000 }).isEmpty)
        var cached = Self.flight
        cached.insert(.init(seconds: -900, north: 5_000_000, east: 0, camera: "Phone B", error: 45), at: 1)
        #expect(PhotoFixFusion.unrefreshedFixes(try Self.fixes(cached).filter { ($0.accuracyMeters ?? 0) <= 1_000 }).isEmpty)
    }

    /// One phone: at the departure airport, an hour later a photo 30 km away (the last fix before the
    /// phone lost its signal on the climb), seven minutes later 600 km on and descending: set aside.
    @Test func aFixFromTheClimbCarriedOnIsSetAside() throws {
        let readings: [Reading] = [
            .init(seconds: 0, north: 0, east: 0, error: 7), .init(seconds: 10, north: 5, east: 0, error: 7),
            .init(seconds: 3_600, north: 18_000, east: 25_000, error: 90),
            .init(seconds: 4_020, north: 300_000, east: -520_000, error: 5), .init(seconds: 4_060, north: 299_000, east: -526_000, error: 8),
            .init(seconds: 4_800, north: 290_000, east: -560_000, error: 5),
        ]
        let fixes = try Self.fixes(readings)
        let found = PhotoFixFusion.unrefreshedFixes(fixes)
        #expect(found.map(\.id) == [fixes[2].id] && found.first?.before == fixes[1].id && found.first?.after == fixes[3].id)
        // A ground trip with the same shape is no flight: the jump is too short and nothing is set aside.
        let short: [Reading] = [
            .init(seconds: 0, north: 0, east: 0), .init(seconds: 10, north: 5, east: 0),
            .init(seconds: 3_600, north: 1_800, east: 2_500), .init(seconds: 3_620, north: 30_000, east: -52_000),
            .init(seconds: 3_700, north: 30_100, east: -52_600),
        ]
        #expect(PhotoFixFusion.lateFlightFixes(try Self.fixes(short)).isEmpty)
    }

    /// The trip's stored route evidence is made exactly as before: the rule is read on the map only, so no
    /// saved analysis goes stale and nothing on screen waits for the route to be found again.
    @Test func theStoredPhotoBundleIsTheSameAsBefore() throws {
        let temporal = TemporalSnapshot(sources: [], points: [], clockRevisions: [], locationRevisions: [], intervals: [])
        for (readings, golden) in [(Self.paddle, "28eb6b40df2f48540dd370d0bb71a338124fb1aa9c3c1d14f20fc7b33157122a"), (Self.flight, "3fff5ee50551ce52dab0420432390272d9cf168150112b354570743324eccfaa")] {
            let records = Self.records(readings)
            let bundle = try #require(try PhotoGPSEvidence.make(trip: trip(records), photos: records, temporal: temporal, decisions: .init(), width: 1))
            let digest = FileDigest.sha256(bundle.rawData)
            #expect(digest == golden, "\(digest)")
        }
    }
}
