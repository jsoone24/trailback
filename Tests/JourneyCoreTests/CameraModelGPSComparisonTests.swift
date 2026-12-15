import Foundation
import Testing
@testable import JourneyCore

struct CameraModelGPSComparisonTests {
    @Test func reviewsAllNearestCaptureTiesAndUsesOriginalCoordinates() throws {
        let start = Date(), unrelatedCoordinate = try GeoCoordinate(latitude: 10, longitude: 60)
        var records = [UUID: PhotoMetadata](), moments = [TripPhotoMoment]()
        @discardableResult func add(_ model: String?, _ seconds: Double?, _ latitude: Double?) -> UUID {
            let id = UUID()
            records[id] = PhotoMetadata(capturedAt: nil, timezoneOffset: nil, camera: model, lens: nil,
                width: 40, height: 40, orientation: 1, latitude: latitude, longitude: 0)
            moments.append(TripPhotoMoment(photoID: id, time: seconds.map(start.addingTimeInterval), coordinate: unrelatedCoordinate,
                locationBasis: .humanAnchor, clockRevisionID: nil, locationRevisionID: nil))
            return id
        }
        let target = add(" A ", 0, 0), before = add("A", -300, 0), after = add("A", 10, 0.0001)
        add("A", 11, 45); add("B", -1, 60); add("A", -301, nil); add("A", nil, 0)
        func compare() throws -> CameraModelGPSComparison {
            try #require(CameraModelGPSComparison.compare(target: target, moments: moments.reversed()) { records[$0] })
        }
        let initial = try compare()
        #expect(initial.bracketsAgree && initial.samples.map(\.id) == [before, after])
        #expect(try #require(initial.samples.last?.distanceMeters) < 12)
        let tie = add("A", 10, 1)
        let ambiguous = try compare()
        #expect(!ambiguous.bracketsAgree && Set(ambiguous.samples.map(\.id)) == [before,after,tie])
        records[tie] = nil
        let concurrent = add("A", 0, 1)
        #expect(try !compare().bracketsAgree)
        records[concurrent] = nil
        let missing = add("A", -1, nil)
        let incomplete = try compare()
        #expect(!incomplete.bracketsAgree && incomplete.samples.first?.id == missing && incomplete.samples.first?.distanceMeters == nil)
        let untimed = add("A", nil, 0), unmodeled = add(" ", 1, 0)
        for id in [missing, untimed, unmodeled] {
            #expect(CameraModelGPSComparison.compare(target: id, moments: moments) { records[$0] } == nil)
        }
    }

    @Test func longRepeatedReferenceCannotMoveAnotherCameraAndManualReviewSurvivesReopening() async throws {
        let f = try ArchiveFixture(); defer { f.clean() }
        let helper = PhotoGPSEvidenceTests()
        for (name, stamp, model, latitude) in [("one","00:00:00","B",1.0),("two","00:09:58","B",1.0),
            ("target","00:10:00","A",0.0),("three","00:10:05","B",1.0),("four","00:14:00","B",1.0)] {
            _ = try helper.photo(f, name + ".jpg", time: "2026:06:14 " + stamp, coordinate: (latitude, 0.5), camera: model)
        }
        let (s, trip) = try await helper.trip(f)
        let target = try #require(try await s.snapshot().photos.first { $0.filename == "target.jpg" })
        let item = try await s.photoMetadataReviewTarget(tripID: trip.trip.id, photoID: target.id)
        #expect(item.references.count == 2 && item.repeatedReferenceRun?.count == 4)
        #expect(item.proposedCoordinate == nil && item.radiusMeters == nil)
        #expect(try await s.photoMetadataSuggestions(tripID: trip.trip.id).contains(item))
        await #expect(throws: AIPhotoError.invalidContext) {
            try await s.reviewPhotoMetadataSuggestion(item, decision: .apply, placeName: "No fix",
                applyLocation: true, reportedTime: nil, displayTimeZoneID: "UTC", reason: "No chosen point")
        }
        _ = try await s.reviewPhotoMetadataSuggestion(item, decision: .deferReview, placeName: "",
            applyLocation: false, reportedTime: nil, displayTimeZoneID: "UTC", reason: "Compare photos later")
        let again = try LibrarySession.open(at: f.library)
        #expect(try await again.photoMetadataReviewHistory(tripID: trip.trip.id).last?.suggestion == item)
        #expect(try await again.snapshot().temporal.locationRevision(for: target.id) == nil)
    }

    @Test func competingEmbeddedModelLocationsWithholdPinAndInvalidateAnOlderOffer() async throws {
        let fixture = try ArchiveFixture(); defer { fixture.clean() }
        let helper = PhotoGPSEvidenceTests()
        for (name, minute, camera, lat) in [("a0", 0, "A", 0.0), ("b1", 1, "B", 0.02),
            ("a2", 2, "A", 0.0), ("b3", 3, "B", 0.02), ("a4", 30, "A", 0.0)] {
            _ = try helper.photo(fixture, name + ".jpg", time: String(format: "2026:06:14 00:%02d:00", minute),
                coordinate: (lat, 0.5), camera: camera)
        }
        let (library, trip) = try await helper.trip(fixture)
        let photos = try await library.snapshot().photos
        let target = try #require(photos.first { $0.filename == "a2.jpg" })
        let last = try #require(photos.first { $0.filename == "a4.jpg" })
        _ = try await library.setPhotoPlaceAnchor(photoID: last.id, expectedRevisionID: nil, placeName: "Other location",
            coordinate: .init(latitude: 2, longitude: 0.5), radiusMeters: 40, reason: "Synthetic edited neighbor")
        let initial = try await library.photoMetadataReviewTarget(tripID: trip.trip.id, photoID: target.id)
        #expect(initial.proposedCoordinate == (try GeoCoordinate(latitude: 0.02, longitude: 0.5)))
        _ = try await library.correctClock(photoIDs: [last.id], parameters: .init(timeZoneID: "UTC",
            reportedCaptureTime: TripTests.start.addingTimeInterval(240)), reason: "Synthetic clock reference")
        await #expect(throws: AIPhotoError.staleInput) {
            try await library.reviewPhotoMetadataSuggestion(initial, decision: .apply, placeName: "Old pin",
                applyLocation: true, reportedTime: nil, displayTimeZoneID: "UTC", reason: "Outdated")
        }
        let fresh = try await library.photoMetadataReviewTarget(tripID: trip.trip.id, photoID: target.id)
        #expect(fresh.hasConflictingCameraLocations && fresh.proposedCoordinate == nil && fresh.radiusMeters == nil)
        #expect(fresh.references.count == 2 && fresh.originalGPSContext?.count == 2 && fresh.id != initial.id)
        let originalReference = try #require(fresh.originalGPSContext?.first { $0.photoID == last.id })
        #expect(originalReference.coordinate == (try GeoCoordinate(latitude: 0, longitude: 0.5)))
        #expect(originalReference.locationRevisionID == nil && originalReference.placeName == nil && originalReference.clockRevisionID != nil)
        #expect(try await library.photoMetadataSuggestions(tripID: trip.trip.id).contains(fresh))
        let file = fixture.library.appendingPathComponent("Archive.sqlite")
        let before = try FileDigest.sha256(of: file)
        await #expect(throws: AIPhotoError.invalidContext) {
            try await library.reviewPhotoMetadataSuggestion(fresh, decision: .apply, placeName: "Missing pin",
                applyLocation: true, reportedTime: nil, displayTimeZoneID: "UTC", reason: "No chosen location")
        }
        #expect(try FileDigest.sha256(of: file) == before)
        _ = try await library.reviewPhotoMetadataSuggestion(fresh, decision: .deferReview, placeName: "",
            applyLocation: false, reportedTime: nil, displayTimeZoneID: "UTC", reason: "Both camera locations have support")
        let reopened = try LibrarySession.open(at: fixture.library)
        #expect(try await reopened.photoMetadataReviewHistory(tripID: trip.trip.id).last?.suggestion == fresh)
        #expect(try await reopened.snapshot().temporal.locationRevision(for: target.id) == nil)
    }

    @Test func conditionalAccessClosesOnlyTheModeItGoverns() {
        func open(_ key: String, _ mode: RoadMode) -> Bool {
            !NetworkAccess.directions(tags: ["highway": "residential", key: "no @ (Mo-Fr)"], mode: mode).isEmpty
        }
        // Rules on the routed mode's access or direction close the way to that mode alone.
        let closes: [String: Set<RoadMode>] = [
            "motor_vehicle:conditional": [.driving], "motorcar:conditional": [.driving],
            "oneway:motor_vehicle:conditional": [.driving], "motor_vehicle:backward:conditional": [.driving],
            "foot:conditional:forward": [.walking], "foot:conditional": [.walking], "oneway:foot:conditional": [.walking],
            "bicycle:conditional": [.cycling], "oneway:bicycle:conditional": [.cycling],
            "vehicle:conditional": [.driving, .cycling], "oneway:conditional": [.driving, .cycling],
            "access:conditional": Set(RoadMode.allCases), "access:forward:conditional": Set(RoadMode.allCases)]
        for (key, modes) in closes {
            for mode in RoadMode.allCases { #expect(open(key, mode) == !modes.contains(mode), "\(key) \(mode)") }
        }
        // Rules about speed, weight, lanes, other vehicle classes or anything unknown close nothing.
        for key in ["hgv:conditional", "maxspeed:conditional", "maxweightrating:hgv:conditional", "hov:lanes:conditional",
                    "bus:lanes:conditional", "toll:conditional", "access:lanes:conditional", "여행:conditional:방향"] {
            for mode in RoadMode.allCases { #expect(open(key, mode), "\(key) \(mode)") }
        }
        for mode in RoadMode.allCases {
            #expect(!NetworkAccess.directions(tags: ["highway":"residential", "name:ko":"길", "conditional":"text"], mode: mode).isEmpty)
        }
    }

    @Test func oneWayRoadWithUnrelatedConditionalRulesStaysRoutable() throws {
        func xml(_ extra: String) -> Data {
            Data("""
            <osm><node id='1' lat='0' lon='0'/><node id='2' lat='0' lon='0.001'/><node id='3' lat='0' lon='0.002'/>
            <way id='10'><nd ref='1'/><nd ref='2'/><nd ref='3'/><tag k='highway' v='motorway'/><tag k='oneway' v='yes'/>\(extra)</way></osm>
            """.utf8)
        }
        let unrelated = try OSMNetworkParser.parse(xml("<tag k='hgv:conditional' v='no @ (05:00-02:00)'/><tag k='maxspeed:conditional' v='110 @ wet'/>"))
        let path = try #require(try RoadRouter.candidates(in: unrelated, waypoints: [1, 3], mode: .driving).first)
        #expect(path.nodeIDs == [1, 2, 3])
        let closed = try OSMNetworkParser.parse(xml("<tag k='motor_vehicle:conditional' v='no @ (Mo-Fr)'/>"))
        #expect(try RoadRouter.candidates(in: closed, waypoints: [1, 3], mode: .driving).isEmpty)
    }

    @Test func railFerryAndBoatLinesCloseOnlyForConditionalAccessOrDirection() throws {
        func network(_ tags: [String: String]) -> RoadNetwork {
            let a = try! GeoCoordinate(latitude: 0, longitude: 0), b = try! GeoCoordinate(latitude: 0, longitude: 0.01)
            return RoadNetwork(nodes: [1: NetworkNode(id: 1, coordinate: a, tags: [:]), 2: NetworkNode(id: 2, coordinate: b, tags: [:])],
                ways: [NetworkWay(id: 10, nodeIDs: [1, 2], tags: tags)], restrictions: [], warnings: [])
        }
        let rail = ["railway": "rail"], ferry = ["route": "ferry"]
        #expect(TransportNetworkRouter.hasEligibleWays(in: network(rail.merging(["maxspeed:conditional": "80 @ wet"]) { $1 }), mode: .rail))
        #expect(!TransportNetworkRouter.hasEligibleWays(in: network(rail.merging(["access:conditional": "no @ (Su)"]) { $1 }), mode: .rail))
        #expect(TransportNetworkRouter.hasEligibleWays(in: network(ferry.merging(["fee:conditional": "yes @ (May-Sep)"]) { $1 }), mode: .ferry))
        #expect(!TransportNetworkRouter.hasEligibleWays(in: network(ferry.merging(["oneway:conditional": "yes @ (Mo-Fr)"]) { $1 }), mode: .ferry))
        let boat: [String: String] = ["attraction": "boat_ride"]
        #expect(ExcursionPassage.isLine(NetworkWay(id: 1, nodeIDs: [1, 2], tags: boat.merging(["fee:conditional": "no @ (Mo)"]) { $1 })))
        #expect(!ExcursionPassage.isLine(NetworkWay(id: 1, nodeIDs: [1, 2], tags: boat.merging(["access:conditional": "no @ (Nov-Mar)"]) { $1 })))
        // A ferry route relation lends its line to an untagged member way unless its own access is conditional.
        func members(_ tag: String) throws -> [NetworkWay] {
            try OSMNetworkParser.parse(Data("""
            <osm><node id='1' lat='0' lon='0'/><node id='2' lat='0' lon='0.01'/><way id='10'><nd ref='1'/><nd ref='2'/></way>
            <way id='11'><nd ref='1'/><nd ref='2'/><tag k='highway' v='service'/></way>
            <relation id='20'><member type='way' ref='10' role=''/><tag k='type' v='route'/><tag k='route' v='ferry'/>\(tag)</relation></osm>
            """.utf8), includeTransportWays: true).ways
        }
        #expect(try members("<tag k='fee:conditional' v='yes @ (May-Sep)'/>").map(\.id).sorted() == [10, 11])
        #expect(try members("<tag k='access:conditional' v='no @ (Nov-Mar)'/>").map(\.id) == [11])
    }
}
