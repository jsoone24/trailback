import Foundation
import Testing
@testable import JourneyCore

struct AirportCameraPassageTests {
    private struct Fixture {
        let from: AirportPlace, to: AirportPlace
        let conflict: AirportPhotoClockComparison
        var moments: [TripPhotoMoment] = []
        var metadata: [UUID: PhotoMetadata] = [:]
        init() throws {
            func airport(_ x: Double) throws -> AirportPlace {
                .init(id: String(x), iata: nil, name: "Test", coordinate: try .init(latitude: 0, longitude: x),
                      country: "", type: "large_airport", scheduledService: true)
            }
            from = try airport(0); to = try airport(5)
            let edge = Date(timeIntervalSince1970: 4100)
            conflict = .init(id: "test", first: .init(airport: from, photos: [.init(id:UUID(),time:edge,coordinate:from.coordinate)]),
                second: .init(airport: to,photos:[.init(id:UUID(),time:edge.addingTimeInterval(17),coordinate:to.coordinate)]),
                separationMeters:GeoMath.distance(from.coordinate,to.coordinate),recordedSeconds:17)
            try add(0, "00:10:00"); try add(2, "00:30:00"); try add(5, "01:05:00")
        }
        mutating func add(_ x: Double, _ clock: String, model: String = "Model A") throws {
            let wall = "1970:01:01 " + clock, coord = try GeoCoordinate(latitude:0,longitude:x)
            let m = PhotoMetadata(capturedAt:wall,timezoneOffset:"+00:00",camera:model,lens:nil,width:10,height:10,
                                  orientation:1,latitude:0,longitude:x)
            let p = TripPhotoMoment(photoID: UUID(), time: try CameraClock.resolve(m).original, coordinate:coord, locationBasis:.embedded,
                                    clockRevisionID:nil,locationRevisionID:nil)
            metadata[p.id] = m; moments.append(p)
        }
        mutating func missing(_ clock: String, model: String = "Model A", offset: String? = "+00:00") throws -> UUID {
            let id = UUID(), wall = "1970:01:01 " + clock
            let m = PhotoMetadata(capturedAt:wall, timezoneOffset:offset, camera:model,lens:nil,width:10,height:10,
                                  orientation:1,latitude:nil,longitude:nil)
            metadata[id] = m
            moments.append(.init(photoID:id,time:try CameraClock.resolve(m).original,coordinate:nil,locationBasis:.unknown,
                                 clockRevisionID:nil,locationRevisionID:nil))
            return id
        }
        func run(_ excluded: Set<UUID> = [], transfer: Bool = false) throws -> [AirportCameraPassage] {
            var airports = [from, to]
            if transfer { airports.append(.init(id:"transfer",iata:nil,name:"Another airport",coordinate:moments[1].coordinate!,
                                               country:"",type:"large_airport",scheduledService:true)) }
            return try AirportCameraPassage.find(for:conflict,moments:moments.reversed(),metadata:metadata,
                excluding:excluded,catalog:AirportCatalog(data: JSONEncoder().encode(airports)))
        }
    }

    @Test func comparesOneModelsActualOrderedPointsWithoutBorrowingFromOtherCameras() throws {
        var f = try Fixture(); let expected = f.moments.map(\.id)
        try f.add(0,"01:04:59",model:"Other camera")
        let passage = try #require(try f.run().first)
        #expect(passage.samples.map(\.id) == expected)
        #expect(passage.longestGap == 35*60)
        #expect(try f.run([expected[1]]).isEmpty)
        #expect(passage.otherAirports.isEmpty)
        #expect(try f.run(transfer:true).first?.otherAirports.map(\.id) == ["transfer"])
    }

    @Test func rejectsUnreliableIntermediateFixesAndImpossibleJumps() throws {
        var f = try Fixture()
        let m = f.moments[1]
        f.moments[1] = .init(photoID:m.id,time:m.time,coordinate:m.coordinate,locationBasis:.reviewedEstimate,clockRevisionID:nil,locationRevisionID:UUID())
        #expect(try f.run().isEmpty)
        f.moments[1] = .init(photoID:m.id,time:m.time?.addingTimeInterval(30),coordinate:m.coordinate,locationBasis:.embedded,clockRevisionID:nil,locationRevisionID:nil)
        #expect(try f.run().isEmpty)
        f.moments[1] = m
        try f.add(3,"00:30:01")
        #expect(try f.run().isEmpty)
    }

    @Test func unlocatedPhotoUsesAConditionalRangeFromTheCloserReferenceOnly() throws {
        var f = try Fixture()
        let wanted = try f.missing("00:28:00")
        let late = try f.missing("00:48:00")
        _ = try f.missing("01:05:00")
        _ = try f.missing("00:30:00")
        _ = try f.missing("00:28:01",model:"Second camera")
        _ = try f.missing("00:28:02",offset:nil)
        let changed = try f.missing("00:28:03")
        let passage = try #require(try f.run([changed]).first)
        #expect(passage.unlocated.map(\.id) == [wanted,late])
        let item = passage.unlocated[0]
        #expect(item.before.id == f.moments[0].id && item.after.id == f.moments[1].id)
        #expect(item.earlierSeconds == 1080 && item.laterSeconds == 120)
        #expect(item.limitingPhoto.id == f.moments[1].id && item.radiusMeters == 50_600)
        #expect(passage.unlocated[1].radiusMeters == nil)
        #expect(!passage.samples.contains { $0.id == wanted })
        #expect(f.moments.first { $0.id == wanted }?.coordinate == nil)
    }

    @Test func simultaneousDisagreementAtReferenceIsNotAnArbitraryTieBreak() throws {
        var f = try Fixture(); _ = try f.missing("00:29:45")
        try f.add(2.0002, "00:30:00")
        let passage = try #require(try f.run().first)
        #expect(passage.unlocated.isEmpty)
    }
    @Test func ordinaryLegIsBoundedAndCanCompareTwoAirportFixesWithoutAnInteriorFix() throws {
        var f = try Fixture()
        let anchors = [f.moments[0], f.moments[2]]
        f.moments.remove(at: 1)
        let wanted = try f.missing("01:04:00")
        try f.add(0,"04:10:00"); try f.add(5,"05:05:00")
        _ = try f.missing("05:04:00")
        let catalog = try AirportCatalog(data: JSONEncoder().encode([f.from, f.to]))
        func run(reversed: Bool = false, digest: String? = nil, changed: Set<UUID> = []) throws -> [AirportCameraPassage] {
            let c = RecallAirLegCandidate(id:"observed",start:anchors[0].time!,end:anchors[1].time!,
                from:reversed ? f.to : f.from, to:reversed ? f.from : f.to, observationIDs:anchors.map(\.id),
                airportSourceDigest:digest ?? catalog.sourceDigest,minimumDisplacementMeters:f.conflict.separationMeters,assumptions:[])
            return try AirportCameraPassage.find(for:c,moments:f.moments.reversed(),metadata:f.metadata,excluding:changed,catalog:catalog)
        }
        let result = try run()
        let p = try #require(result.first)
        #expect(result.count == 1 && p.samples.map(\.id) == anchors.map(\.id) && p.otherAirports.isEmpty)
        #expect(p.unlocated.map(\.id) == [wanted] && p.unlocated[0].radiusMeters == 25_400)
        #expect(try run(reversed: true).isEmpty)
        #expect(try run(digest: "superseded").isEmpty)
        #expect(try run(changed: [anchors[1].id]).isEmpty)
        #expect(try run(changed: [wanted]).first?.unlocated.isEmpty == true)
    }

}
