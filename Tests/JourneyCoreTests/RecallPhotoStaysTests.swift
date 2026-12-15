import Foundation
import Testing
@testable import JourneyCore

struct RecallPhotoStaysTests {
    private let base = Date(timeIntervalSince1970: 1_800_000_000)
    /// A point `north` and `east` metres from a fixed synthetic origin.
    private func at(_ north: Double, _ east: Double) -> GeoCoordinate {
        try! GeoCoordinate(latitude: 10 + north / 111_320, longitude: 20 + east / (111_320 * cos(10 * .pi / 180)))
    }
    private func sample(_ minute: Double, _ north: Double, _ east: Double, accuracy: Double? = 15, reader: String = "phone") -> RecallPhotoStays.Sample {
        .init(id: UUID(), time: base.addingTimeInterval(minute * 60), coordinate: at(north, east), accuracyMeters: accuracy, reader: reader)
    }

    @Test func noisyPhotosAtOnePlaceAreOneStayAndTheStrayOnesAreSnapped() {
        // An hour in a tall building: phones within ~40 m, one fix 170 m off and one 230 m off with
        // a broad error, each with photos back at the building straight before and after.
        var samples = (0..<30).map { sample(Double($0) * 2, Double($0 % 5) * 8, Double($0 % 3) * -10) }
        let stray = sample(21, 0, -170, accuracy: 47), broad = sample(41, 150, -170, accuracy: 296)
        samples += [stray, broad]
        let stays = RecallPhotoStays.stays(samples.shuffled())
        #expect(stays.count == 1)
        #expect(stays[0].photoIDs.count == 32)
        #expect(Set(stays[0].snapped.keys) == [stray.id, broad.id])
        #expect(GeoMath.distance(stays[0].centre, at(16, -10)) < 25)
        // The centre is one of the photos' own positions.
        #expect(samples.contains { $0.id == stays[0].centrePhotoID && $0.coordinate == stays[0].centre })
    }

    /// More stays than are made on the calling thread: a place every hour, each kilometre on, with an
    /// owner's block among them.
    @Test func staysMadeSideBySideAreThoseMadeInTurn() {
        var samples: [RecallPhotoStays.Sample] = []
        for place in 0..<200 {
            let start = Double(place) * 60, north = Double(place) * 1_000
            for photo in 0..<8 {
                let minute: Double = start + Double(photo) * 2
                let offset: Double = Double(photo % 3) * 9, west: Double = Double(photo % 4) * -7
                samples.append(sample(minute, north + offset, west))
            }
            samples.append(sample(start + 7, north + 160, 0, accuracy: 60))
        }
        let owner = (cellID: UUID(), photoIDs: samples[9..<20].map(\.id))
        let inTurn = RecallPhotoStays.stays(samples, ownerRuns: [owner], width: 1)
        let sideBySide = RecallPhotoStays.stays(samples, ownerRuns: [owner], width: 4)
        #expect(inTurn.count > 150)
        #expect(inTurn == sideBySide)
        #expect(inTurn.contains { $0.ownerCellID == owner.cellID })
    }

    @Test func aWalkAwayEndsTheStayAndAPauseStartsTheNext() {
        let first = (0..<6).map { sample(Double($0), 0, 0) }
        let walk = (1...4).map { sample(6 + Double($0), Double($0) * 150, 0) }
        let second = (0..<6).map { sample(11 + Double($0), 600, 10) }
        let stays = RecallPhotoStays.stays(first + walk + second)
        #expect(stays.count == 2)
        #expect(stays[0].photoIDs == first.map(\.id))
        #expect(stays[1].photoIDs.suffix(6) == second.map(\.id))
        // Two places 80 m apart with a 12-minute pause are two stays.
        let a = (0..<6).map { sample(Double($0), 0, 0) }, b = (0..<6).map { sample(18 + Double($0), 0, 80) }
        #expect(RecallPhotoStays.stays(a + b).count == 2)
    }

    @Test func aCameraThatKeepsOneFixDoesNotPullTheCentre() {
        // The phones agree at the origin; a camera repeats one fix 90 m east for every photo.
        let phones = (0..<8).map { sample(Double($0) * 2, 0, Double($0)) }
        let camera = (0..<40).map { sample(Double($0) * 0.4, 0, 90, accuracy: nil, reader: "camera") }
        let stays = RecallPhotoStays.stays(phones + camera)
        #expect(stays.count == 1)
        #expect(GeoMath.distance(stays[0].centre, at(0, 4)) < 10)
    }

    @Test func aRoughReadingDoesNotBridgeAPauseNorSetTheCentre() {
        // Outside for six minutes, a rough guess placed at the spot, then inside eleven minutes after the
        // last firm photo: two visits, the guess in neither centre.
        let outside = (0..<6).map { sample(Double($0), 0, 0) }
        let guess = RecallPhotoStays.Sample(id: UUID(), time: base.addingTimeInterval(11 * 60), coordinate: at(5, 5), accuracyMeters: 250,
            reader: "estimate", firm: false)
        let inside = (0..<6).map { sample(16 + Double($0), 30, 20) }
        let stays = RecallPhotoStays.stays(outside + [guess] + inside)
        #expect(stays.count == 2)
        #expect(stays.allSatisfy { $0.centrePhotoID != guess.id })
        // Without the guess being rough, it bridges the two into one.
        let firm = RecallPhotoStays.Sample(id: guess.id, time: guess.time, coordinate: guess.coordinate, accuracyMeters: 250, reader: "estimate")
        #expect(RecallPhotoStays.stays(outside + [firm] + inside).count == 1)
    }

    @Test func aRoughReadingAtTheCentreDoesNotBringALookalikeBack() {
        // Six minutes at the spot, a photo 200 m off that shows the place, a rough guess at the spot,
        // then the photos go on 900 m away: the owner left; nothing firm came back.
        let stay = (0..<6).map { sample(Double($0), 0, 0) }
        let off = sample(7, 200, 0)
        let guess = RecallPhotoStays.Sample(id: UUID(), time: base.addingTimeInterval(8 * 60), coordinate: at(0, 0), accuracyMeters: 250,
            reader: "estimate", firm: false)
        let later = (0..<6).map { sample(9 + Double($0), 900, 0) }
        let stays = RecallPhotoStays.stays(stay + [off, guess] + later) { _, _ in true }
        #expect(stays.first?.photoIDs == stay.map(\.id))
        // A firm photo back at the spot does bring it back.
        let back = sample(8, 0, 0)
        #expect(RecallPhotoStays.stays(stay + [off, back] + later) { _, _ in true }.first?.photoIDs.contains(off.id) == true)
    }

    @Test func goingInsideAfterAPauseIsAVisitOfItsOwnOnlyWhenThePhotosAgree() {
        func read(_ samples: [RecallPhotoStays.Sample], _ setting: RecallPhotoStays.Setting?) -> [RecallPhotoStays.Sample] {
            samples.map { .init(id: $0.id, time: $0.time, coordinate: $0.coordinate, accuracyMeters: $0.accuracyMeters, reader: $0.reader, setting: setting) }
        }
        // Six minutes outside, a three-minute pause, six minutes inside the building 40 m away.
        let outside = read((0..<6).map { sample(Double($0), 0, 0) }, .outdoor)
        let inside = read((0..<6).map { sample(8 + Double($0), 40, 0) }, .indoor)
        #expect(RecallPhotoStays.stays(outside + inside).count == 2)
        // Unread photos, or a short pause, or too few read photos on one side keep one stay.
        #expect(RecallPhotoStays.stays(read(outside, nil) + read(inside, nil)).count == 1)
        let close = read((0..<6).map { sample(6.5 + Double($0), 40, 0) }, .indoor)
        #expect(RecallPhotoStays.stays(outside + close).count == 1)
        let fewRead = Array(read(Array(inside.prefix(2)), .indoor)) + read(Array(inside.dropFirst(2)), nil)
        #expect(RecallPhotoStays.stays(outside + fewRead).count == 1)
    }

    @Test func tooShortOrTooFewIsNoStay() {
        #expect(RecallPhotoStays.stays((0..<10).map { sample(Double($0) * 0.2, 0, 0) }).isEmpty)
        #expect(RecallPhotoStays.stays([sample(0, 0, 0), sample(9, 0, 0)]).isEmpty)
    }

    @Test func theOwnersBlockIsOneStayAndCutsTheAppsStays() {
        let before = (0..<6).map { sample(Double($0), 0, 0) }
        // Spread over 400 m, but the owner made them one block.
        let block = (0..<4).map { sample(6 + Double($0), 0, Double($0) * 130) }
        let after = (0..<6).map { sample(10 + Double($0), 0, 0) }
        let cell = UUID()
        let stays = RecallPhotoStays.stays(before + block + after, ownerRuns: [(cell, block.map(\.id))])
        #expect(stays.map(\.ownerCellID) == [nil, cell, nil])
        #expect(stays[1].photoIDs == block.map(\.id))
        #expect(stays[0].photoIDs == before.map(\.id) && stays[2].photoIDs == after.map(\.id))
    }

    private func observation(_ photo: UUID, _ minute: Double, _ north: Double, _ east: Double, origin: TrackObservation.Origin = .photoGPS) -> TrackObservation {
        let kind = origin == .humanPhotoPlace ? "humanPlace" : "embeddedGPS"
        return TrackObservation(sourceID: UUID(), segmentID: "phone", timestamp: base.addingTimeInterval(minute * 60), coordinate: at(north, east),
            accuracyMeters: 15, origin: origin, sourcePath: "photos/\(photo.uuidString)/\(kind)")
    }

    @Test func aPhotoTheOwnerPlacedIsNeverPartOfAStay() {
        // A café: photos within 50 m; the owner pins one 250 m off, which the noise rule would take in,
        // and trusts another as recorded 200 m off.
        let photos = (0..<6).map { _ in UUID() }
        var observations = [0, 1, 3, 5].map { observation(photos[$0], Double($0) * 3, 0, Double($0) * 10) }
        observations.append(observation(photos[2], 6, 0, 250, origin: .humanPhotoPlace))
        observations.append(observation(photos[4], 12, 0, -200))
        let stays = LibrarySession.recallPhotoStays(observations: observations, cells: [], trustedPhotoIDs: [photos[4]])
        #expect(stays.count == 1)
        let members = Set(stays.flatMap(\.photoIDs).compactMap { id in observations.first { $0.id == id }?.recallPhotoID })
        #expect(members == Set([photos[0], photos[1], photos[3], photos[5]]))
        // Nor in a block of the owner's.
        let block = JournalCell(kind: .photoGroup, photoIDs: photos, origin: .human)
        let owned = LibrarySession.recallPhotoStays(observations: observations, cells: [block], trustedPhotoIDs: [photos[4]])
        #expect(owned.count == 1 && owned[0].ownerCellID == block.id && owned[0].photoIDs.count == 4)
    }

    @Test func gatheringAtAPhotoWithoutAPlaceInTheBlockLeavesTheChoiceToTheApp() {
        let photos = (0..<4).map { _ in UUID() }, unlocated = UUID(), elsewhere = UUID()
        let observations = photos.enumerated().map { observation($0.element, Double($0.offset), 0, Double($0.offset) * 40) }
            + [observation(elsewhere, 30, 5_000, 0)]
        for chosen in [unlocated, elsewhere] {
            var block = JournalCell(kind: .photoGroup, photoIDs: photos + [unlocated], origin: .human)
            block.mapPlacement = .at(photoID: chosen)
            let stays = LibrarySession.recallPhotoStays(observations: observations, cells: [block], trustedPhotoIDs: [])
            // Still one stay of the block, at a centre of its own photos.
            #expect(stays.count == 1 && stays[0].ownerCellID == block.id && stays[0].photoIDs.count == 4)
            #expect(GeoMath.distance(stays[0].centre, at(0, 60)) < 100)
        }
    }

    @Test func aMapDrawsNoRoadGuessInsideAStayNorOneThatMissesItsPhotos() throws {
        // A stay of four photos within 30 m, then a walk 250 m on to another photo.
        let photos = (0..<6).map { _ in UUID() }
        let observations = (0..<4).map { observation(photos[$0], Double($0) * 3, 0, Double($0) * 10) }
            + [observation(photos[4], 14, 250, 0), observation(photos[5], 17, 500, 0)]
        let stays = LibrarySession.recallPhotoStays(observations: observations, cells: [], trustedPhotoIDs: [])
        #expect(stays.count == 1 && stays[0].photoIDs.count == 4)
        func movement(_ from: Int, _ to: Int) -> MovementCandidate {
            MovementCandidate(id: UUID(), sourceID: UUID(), start: observations[from].timestamp, end: observations[to].timestamp,
                pointIDs: [observations[from].id, observations[to].id], kind: .movement, minimumDistanceMeters: nil, modeAlternatives: [.walking], method: "fixture")
        }
        func guess(_ movement: MovementCandidate, _ geometry: [GeoCoordinate]) -> RecallMapLayer {
            var layer = RecallMapLayer(id: movement.id.uuidString, dayKey: nil, start: movement.start, end: movement.end, geometry: geometry,
                observationIDs: movement.pointIDs, kind: .unreviewedHypothesis, title: "fixture", attribution: "fixture", licenseURL: nil)
            layer.movementID = movement.id
            return layer
        }
        let inside = movement(1, 2), out = movement(3, 4), on = movement(4, 5)
        // The road the guesses take lies 250 m off the stay.
        let layers = [guess(inside, [at(0, 250), at(10, 250)]), guess(out, [at(0, 250), at(1, 250)]),
                      guess(on, [at(250, 0), at(380, 20), at(500, 0)])]
        let drawn = LibrarySession.drawnRoadCandidates(layers, movements: [inside, out, on], stays: stays, acceptedModes: [:],
            observations: Dictionary(uniqueKeysWithValues: observations.map { ($0.id, $0) }))
        // The guess between photos of the stay and the 1 m guess for a 250 m move are left out; the walk on stays.
        #expect(drawn.map(\.id) == [on.id.uuidString])
        // A mode the owner chose draws the move inside the stay all the same.
        let chosen = LibrarySession.drawnRoadCandidates(layers, movements: [inside, out, on], stays: stays, acceptedModes: [inside.id: .walking],
            observations: Dictionary(uniqueKeysWithValues: observations.map { ($0.id, $0) }))
        #expect(chosen.map(\.id) == [inside.id.uuidString, on.id.uuidString])
        // Many layers are judged side by side in runs: the same layers in the same order as one at a time.
        let many = (0..<100).flatMap { _ in layers }
        func judged(_ width: Int) -> [String] {
            LibrarySession.drawnRoadCandidates(many, movements: [inside, out, on], stays: stays, acceptedModes: [:],
                observations: Dictionary(uniqueKeysWithValues: observations.map { ($0.id, $0) }), width: width).map(\.id)
        }
        #expect(judged(4) == judged(1))
        #expect(judged(4) == Array(repeating: on.id.uuidString, count: 100))
    }

    @Test func aRoadFromAPhotoPlacedByItsTimeIsMeasuredFromThatPlace() throws {
        // Two photos 2 km apart as recorded; the first is a stale fix the journey placed by its time 1.8 km on.
        let proposal = UUID()
        let observations = [observation(UUID(), 0, 0, 0), observation(UUID(), 1, 0, 2_000)]
        let start = observations[0].id, end = observations[1].id
        let byID = Dictionary(uniqueKeysWithValues: observations.map { ($0.id, $0) })
        let movement = MovementCandidate(id: UUID(), sourceID: UUID(), start: observations[0].timestamp, end: observations[1].timestamp,
            pointIDs: [start, end], kind: .movement, minimumDistanceMeters: nil, modeAlternatives: [.road], method: "fixture")
        func slice(_ geometry: [GeoCoordinate]) -> RecallMapLayer {
            var layer = RecallMapLayer(id: UUID().uuidString, dayKey: nil, start: movement.start, end: movement.end, geometry: geometry,
                observationIDs: movement.pointIDs, kind: .unreviewedHypothesis, title: "fixture", attribution: "fixture", licenseURL: nil)
            layer.movementID = movement.id
            layer.roadProposalID = proposal
            return layer
        }
        let fromPlace = slice([at(0, 1_800), at(20, 1_900), at(0, 2_000)])
        let fromRecord = slice([at(0, 0), at(20, 100), at(0, 200)])
        let timePlaced = [proposal: [start: at(0, 1_800)]]
        func drawn(_ layer: RecallMapLayer, _ placed: [UUID: [UUID: GeoCoordinate]]) -> Bool {
            !LibrarySession.drawnRoadCandidates([layer], movements: [movement], stays: [], acceptedModes: [:],
                observations: byID, timePlaced: placed).isEmpty
        }
        // The 200 m road joins the placed photo to the next one, so it is drawn.
        #expect(drawn(fromPlace, timePlaced))
        // Without the place it is under half the recorded 2 km line, as before.
        #expect(!drawn(fromPlace, [:]))
        // A road that leaves from the record is still held to the recorded line.
        #expect(!drawn(fromRecord, timePlaced))
    }
}
