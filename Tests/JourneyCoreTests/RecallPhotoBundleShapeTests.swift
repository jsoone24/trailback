import Foundation
import Testing
@testable import JourneyCore

/// Whether an itinerary bundle stands on the map as one place or as its walk. Synthetic positions only.
struct RecallPhotoBundleShapeTests {
    private let base = Date(timeIntervalSince1970: 1_800_000_000)
    /// A point `north` and `east` metres from a fixed synthetic origin.
    private func at(_ north: Double, _ east: Double) -> GeoCoordinate {
        try! GeoCoordinate(latitude: 10 + north / 111_320, longitude: 20 + east / (111_320 * cos(10 * .pi / 180)))
    }
    private func point(_ minute: Double, _ north: Double, _ east: Double, accuracy: Double? = 5) -> RecallPhotoBundleShape.Point {
        .init(id: UUID(), time: base.addingTimeInterval(minute * 60), coordinate: at(north, east), accuracyMeters: accuracy)
    }

    @Test func anOpenPlazaWalkedWithAGoodFixSpreadsIntoParts() {
        // Round a 200 m plaza, a photo every 40 m, fixes good to 5 m.
        var points: [RecallPhotoBundleShape.Point] = []
        for step in 0..<20 {
            let along = Double(step) * 40, side = Int(along / 200) % 4, rest = along.truncatingRemainder(dividingBy: 200)
            let (north, east): (Double, Double) = switch side {
            case 0: (0, rest)
            case 1: (rest, 200)
            case 2: (200, 200 - rest)
            default: (200 - rest, 0)
            }
            points.append(point(Double(step) * 2, north, east))
        }
        #expect(RecallPhotoBundleShape.shape(points) == .spread)
        let parts = RecallPhotoBundleShape.parts(points.shuffled())
        #expect(parts.count >= 8)
        // Every photo once, in time order.
        #expect(parts.flatMap { $0 }.map(\.id) == points.map(\.id))
    }

    @Test func aSummitWithJumpingFixesCollapses() {
        // An observation deck: most fixes within 20 m, a third of them thrown 150–250 m off, one at a time.
        var points: [RecallPhotoBundleShape.Point] = []
        for index in 0..<12 {
            let away = index % 3 == 1
            points.append(point(Double(index) * 3, away ? 150 + Double(index) * 8 : Double(index % 2) * 10, away ? -120 : Double(index % 3) * 6,
                accuracy: away ? 65 : 30))
        }
        #expect(RecallPhotoBundleShape.shape(points) == .collapsed)
        #expect(RecallPhotoBundleShape.parts(points).count == 1)
    }

    @Test func aBroadFixWanderingToAndFroCollapses() {
        // Indoors: the phone jumps between two spots 120 m apart, two fixes at each, with a broad error.
        let points = (0..<12).map { index in point(Double(index) * 2, (index / 2) % 2 == 0 ? 0 : 120, 0, accuracy: 35) }
        #expect(RecallPhotoBundleShape.shape(points) == .collapsed)
        // The same jumps with a sharp fix are a real walk to and fro.
        let sharp = (0..<12).map { index in point(Double(index) * 2, (index / 2) % 2 == 0 ? 0 : 120, 0, accuracy: 4) }
        #expect(RecallPhotoBundleShape.shape(sharp) == .spread)
    }

    @Test func anOutAndBackWalkWithABroadFixStaysSpreadWhateverItsLength() {
        // Along a waterfront and back, a photo every 25 m, an ordinary 30 m phone error: a walk, not one place.
        for length in [500.0, 2_000, 5_000] {
            let steps = Int(length / 25)
            let out = (0...steps).map { Double($0) * 25 }
            let walk = (out + out.reversed().dropFirst()).enumerated().map { point(Double($0.offset), 0, $0.element, accuracy: 30) }
            #expect(RecallPhotoBundleShape.shape(walk) == .spread, "\(length) m")
            #expect(RecallPhotoBundleShape.parts(walk).count > 2, "\(length) m")
        }
        // Thrown off and straight back, but kilometres away each time: real trips out, never noise.
        let trips = (0..<9).map { index in point(Double(index) * 20, index % 2 == 1 ? 2_000 : Double(index), 0, accuracy: 30) }
        #expect(RecallPhotoBundleShape.shape(trips) == .spread)
    }

    @Test func photosCloseForTheirErrorCollapse() {
        #expect(RecallPhotoBundleShape.shape((0..<6).map { point(Double($0), Double($0) * 8, 0) }) == .collapsed)
        // 100 m apart with a 50 m error is still one place.
        #expect(RecallPhotoBundleShape.shape([point(0, 0, 0, accuracy: 50), point(5, 100, 0, accuracy: 50)]) == .collapsed)
        #expect(RecallPhotoBundleShape.shape([point(0, 0, 0)]) == .collapsed)
        #expect(RecallPhotoBundleShape.shape([]) == .collapsed)
    }

    @Test func theCentreIsAlwaysOneOfThePhotos() throws {
        let points = (0..<7).map { point(Double($0), Double($0 * $0) * 10, Double($0) * 3) }
        let centre = try #require(RecallPhotoBundleShape.centre(points))
        #expect(points.contains(centre))
    }

    @Test func anOwnersBlockWalkedAlongIsNoStayButOneAtAPlaceIs() {
        func observation(_ photo: UUID, _ minute: Double, _ north: Double, _ east: Double, accuracy: Double) -> TrackObservation {
            TrackObservation(sourceID: UUID(), segmentID: "phone", timestamp: base.addingTimeInterval(minute * 60), coordinate: at(north, east),
                accuracyMeters: accuracy, origin: .photoGPS, sourcePath: "photos/\(photo.uuidString)/embeddedGPS")
        }
        // A 600 m walk along a waterfront, fixes good to 5 m: the owner's block of it is a stretch, not a stay.
        let walk = (0..<6).map { _ in UUID() }
        let walked = walk.enumerated().map { observation($0.element, Double($0.offset) * 3, 0, Double($0.offset) * 120, accuracy: 5) }
        let along = JournalCell(kind: .photoGroup, photoIDs: walk, origin: .human)
        #expect(LibrarySession.recallPhotoStays(observations: walked, cells: [along], trustedPhotoIDs: []).allSatisfy { $0.ownerCellID != along.id })
        // A café: the block's photos within 40 m are one stay.
        let cafe = (0..<4).map { _ in UUID() }
        let inside = cafe.enumerated().map { observation($0.element, 40 + Double($0.offset) * 3, 0, Double($0.offset) * 12, accuracy: 15) }
        let block = JournalCell(kind: .photoGroup, photoIDs: cafe, origin: .human)
        let stays = LibrarySession.recallPhotoStays(observations: inside, cells: [block], trustedPhotoIDs: [])
        #expect(stays.count == 1 && stays[0].ownerCellID == block.id)
        // A 5 km waterfront walked out and back with a broad fix: no stay, every photo where it was taken.
        let shore = (0..<21).map { _ in UUID() }
        let walkedBack = shore.enumerated().map { index, photo in
            observation(photo, 100 + Double(index) * 4, 0, Double(index <= 10 ? index : 20 - index) * 500, accuracy: 30)
        }
        let back = JournalCell(kind: .photoGroup, photoIDs: shore, origin: .human)
        #expect(LibrarySession.recallPhotoStays(observations: walkedBack, cells: [back], trustedPhotoIDs: []).allSatisfy { $0.ownerCellID != back.id })
    }
}
