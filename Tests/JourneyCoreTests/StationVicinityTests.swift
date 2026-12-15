import Foundation
import Testing
@testable import JourneyCore

struct StationVicinityTests {
    func files() -> [String: Data] {
        var files = GTFSTests.files
        files["stops.txt"] = Data("""
        stop_id,stop_name,stop_lat,stop_lon,location_type,parent_station
        S,Example Junction,0,0.001,1,
        A,Platform A,0,0,0,S
        B,Platform B,0,0.002,0,S
        C,Other,2,2,0,

        """.utf8)
        return files
    }

    @Test func groupsPlatformsButRejectsTwoStationsOrContradictoryLocations() throws {
        let stations = try PhotoRailStations(GTFSReader.parse(files()))
        func sample(_ seconds: Double, _ longitude: Double, error: Double? = nil, origin: TrackObservation.Origin = .photoGPS) throws -> TrackObservation {
            .init(sourceID: UUID(), segmentID: "test", timestamp: TripTests.start.addingTimeInterval(seconds),
                coordinate: try GeoCoordinate(latitude: 0, longitude: longitude), accuracyMeters: error, origin: origin,
                sourcePath: "photos/" + UUID().uuidString + "/embeddedGPS")
        }
        let a = try sample(0, 0), b = try sample(29, 0.002)
        let match = try #require(try stations.commonStation([a,b]))
        #expect(match.0 == "Example Junction" && match.1 == 2 && match.2 < 1)
        let two = try PhotoRailStations(GTFSReader.parse(GTFSTests.files))
        #expect(try two.commonStation([a,b]) == nil)
        #expect(try stations.commonStation([a,try sample(12, 1, origin: .recordedTrack),b]) == nil)
        #expect(try stations.commonStation([a,try sample(30, -0.001, error: 250)]) == nil)
        #expect(try stations.commonStation([a,try sample(1801, 0)]) == nil)
        #expect(try stations.commonStation([a,try sample(30, 0, origin: .humanPhotoPlace)]) == nil)
    }

    @Test func shortPhotoIntervalCanIdentifyStationWithoutAServiceOrArchiveChange() async throws {
        let f = try ArchiveFixture(); defer { f.clean() }
        let helper = PhotoGPSEvidenceTests()
        _ = try helper.photo(f, "A.jpg")
        _ = try helper.photo(f, "B.jpg", time: "2026:06:14 00:00:29", coordinate: (0,0.002))
        let (lib,trip) = try await helper.trip(f)
        let analysis = try await lib.analyzeTrip(tripID: trip.trip.id, includePhotoGPS: true)
        let movement = try #require(analysis.movements.first { $0.pointIDs.count == 2 })
        let w = try await lib.tripWorkspace(tripID: trip.trip.id)
        let folder = f.root.appendingPathComponent("Station fixture")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false)
        for (name,data) in files() { try data.write(to: folder.appendingPathComponent(name)) }
        let db = f.library.appendingPathComponent("Archive.sqlite"), before = try FileDigest.sha256(of: db)
        let r = try await lib.discoverPhotoRail(tripID: trip.trip.id, revisionID: w.revision.id, analysisID: analysis.id,
            intervals: [DateInterval(start: movement.start, end: movement.end)], input: .folder(folder), movementID: movement.id)
        #expect(r.matches.isEmpty && r.stationVicinities.count == 1)
        #expect(r.stationVicinities.first?.name == "Example Junction")
        #expect(r.stationVicinities.first?.photoCount == 2)
        // No movement selection: the whole map and journal should share exactly the supporting photos.
        let days = try TripRecallDay.days(for: trip.trip)
        let whole = try await lib.discoverPhotoRail(tripID: trip.trip.id, revisionID: w.revision.id, analysisID: analysis.id,
            intervals: days.map(\.interval), referenceFolders: [folder], comparingCorridors: true)
        let context = try #require(whole.stationVicinities.first?.context)
        let other = TripPhotoMoment(photoID: UUID(), time: movement.start.addingTimeInterval(1), coordinate: w.photos[0].coordinate,
            locationBasis: .embedded, clockRevisionID: nil, locationRevisionID: nil)
        let photos = w.photos + [other]
        let pins = try RecallMapPlacePin.groupVisits(RecallMapPlaceGroup.groups(photos: photos, timeZoneID: trip.trip.timeZoneID, contexts: [context], days: days))
        #expect(pins.count == 1 && pins.first?.photoCount == 2)
        #expect(pins.first?.visits.flatMap { $0.photoGroup.photos }.contains(other) == false)
        let episodes = try RecallPhotoEpisodes.groups(photos, timeZoneID: trip.trip.timeZoneID, contexts: [context], days: days)
        #expect(Set(episodes.filter { $0.context?.basis == .stationVicinity }.flatMap { $0.photos.map(\.id) }) == Set(w.photos.map(\.id)))
        let changed = try await lib.discoverPhotoRail(tripID: trip.trip.id, revisionID: w.revision.id, analysisID: analysis.id,
            intervals: days.map(\.interval), referenceFolders: [folder], comparingCorridors: true, excluding: [w.photos[0].id])
        #expect(changed.stationVicinities.isEmpty && whole.commonDirectRoutes.isEmpty)
        #expect(try FileDigest.sha256(of: db) == before)
    }
}
