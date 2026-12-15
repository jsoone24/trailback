import Foundation
import Testing
@testable import JourneyCore

struct PhotoRailCorridorTests {
    @Test func sameStationsButDivergingShapesOrMissingGeometryNeverProduceACommonLine() throws {
        var files = GTFSTests.files
        let feed = try GTFSReader.parse(files)
        let leg = try #require(try feed.scheduledLegs(from: "A", to: "B", day: .init("20260614")).first)
        let trip = try #require(feed.trips[leg.tripID])
        let id = try #require(trip.shapeID)
        func point(_ time: Date, _ coord: GeoCoordinate) -> TrackObservation {
            .init(sourceID: UUID(), segmentID: "s", timestamp: time, coordinate: coord, accuracyMeters: 0, origin: .photoGPS, sourcePath: "test")
        }
        let points = [point(leg.departure.addingTimeInterval(-90), try #require(feed.stops["A"]?.coordinate)),
                      point(leg.arrival.addingTimeInterval(90), try #require(feed.stops["B"]?.coordinate))]
        // Two departures on the same rail line, with drift only at the middle vertex.
        let baseline = String(decoding: files["stop_times.txt"]!, as: UTF8.self)
        files["stop_times.txt"]!.append(Data(baseline.split(separator: "\n")
            .filter { $0.hasPrefix(trip.id + ",") }.map { $0.replacingOccurrences(of: trip.id + ",", with: "second,") + "\n" }.joined().utf8))
        for alternate in ["detour", ""] {
            files["trips.txt"] = Data("route_id,service_id,trip_id,shape_id\n\(trip.routeID),\(trip.serviceID),\(trip.id),\(id)\n\(trip.routeID),\(trip.serviceID),second,\(alternate)\n".utf8)
            files["shapes.txt"] = GTFSTests.files["shapes.txt"]!
            files["shapes.txt"]!.append(Data("detour,0,0,1,0\ndetour,0.002,0.001,2,1\ndetour,0,0.002,3,2\n".utf8))
            // Preserve the bus trip that is also referenced by the authored stop_times table.
            files["trips.txt"]!.append(Data("b,s,bus,bs\n".utf8))
            let window = try PhotoRailWindow.search(feed: GTFSReader.parse(files), points: points, source: "test")
            #expect(!window.candidates.isEmpty)
            if alternate.isEmpty { #expect(!window.directSetComplete) }
            else { #expect(window.candidates.count == 2); #expect(PhotoRailCorridor.compare(window.candidates) == nil) }
        }
    }
}
