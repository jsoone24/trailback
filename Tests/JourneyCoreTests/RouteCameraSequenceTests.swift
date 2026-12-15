import Foundation
import Testing
@testable import JourneyCore

struct RouteCameraSequenceTests {
    @Test func sharedObservationRequiredAndEitherLegOpensSameSequence() throws {
        let source = UUID(), start = Date(timeIntervalSince1970: 1000)
        func point(_ time: Double, _ lon: Double) throws -> TrackObservation {
            .init(sourceID: source, segmentID: "a", timestamp: start.addingTimeInterval(time),
                coordinate: try GeoCoordinate(latitude: 60, longitude: lon), accuracyMeters: nil, origin: .photoGPS,
                sourcePath: "photos/\(UUID().uuidString)/embeddedGPS")
        }
        let x = try point(0, 30), y = try point(30, 30.01), z = try point(91, 30.0001), duplicate = try point(30, 30.01)
        let points = Dictionary(uniqueKeysWithValues: [x,y,z,duplicate].map { ($0.id,$0) })
        func leg(_ first: TrackObservation, _ last: TrackObservation) -> MovementCandidate {
            .init(id: UUID(), sourceID: source, start: first.timestamp, end: last.timestamp, pointIDs: [first.id,last.id],
                kind: .gap, minimumDistanceMeters: nil, modeAlternatives: [.unknown], method: "fixture")
        }
        let a = leg(x,y), b = leg(y,z), day = TripRecallDay(id: "day", number: 1, interval: .init(start: start, duration: 86400))
        func find(_ m: [MovementCandidate], _ id: UUID? = nil, omit: UUID? = nil, endModel: String = "Camera A") -> [RouteCameraSequence] {
            RouteCameraSequence.find(m, points: points, day: day, selected: id) { p in
                guard p.id != omit, let id = p.recallPhotoID else { return nil }
                return .init(id: id, time: p.timestamp, coordinate: p.coordinate,
                    model: p == x ? "CAMERA A" : p == z ? endModel : "Camera B")
            }
        }
        for key in [nil,a.id,b.id] as [UUID?] {
            let item = try #require(find([b,a], key).first)
            #expect(item.incoming == a.id && item.outgoing == b.id)
            #expect(item.captures.map(\.id) == [x,y,z].compactMap(\.recallPhotoID))
            #expect(item.outerDistance < 10 && item.middleDistance > 500)
        }
        #expect(find([a,leg(duplicate,z)]).isEmpty) // Matching time and coordinates are not an observation link.
        #expect(find([a,b,leg(y,x)]).count == 1) // An invalid reverse-time edge cannot supply a second interpretation.
        #expect(find([a,b,leg(y,z)]).isEmpty)
        #expect(find([a,b], UUID()).isEmpty)
        #expect(find([a,b], omit: y.id).isEmpty)
        #expect(find([a,b], endModel: "Camera C").isEmpty)
    }
}
