import Foundation
import Testing
@testable import JourneyCore

/// A photo put into a block of photos taken at one place takes that place; a spread block moves nothing
/// by itself. Synthetic positions only; the photos' recorded GPS is never written.
struct BlockPlaceTests {
    private static let start = Date(timeIntervalSince1970: 1_781_395_200)
    private static func at(_ latitude: Double, _ longitude: Double) -> GeoCoordinate { try! GeoCoordinate(latitude: latitude, longitude: longitude) }
    private static func photo(_ coordinate: GeoCoordinate?, minutes: Double, kind: BlockPlace.Photo.Kind = .gps, id: UUID = UUID()) -> BlockPlace.Photo {
        .init(id: id, time: start.addingTimeInterval(minutes * 60), coordinate: coordinate, kind: kind)
    }
    /// Ten photos at one hotel, all within 30 m of its middle (1e-4° is about 11 m at the equator).
    private static func hotel() -> [BlockPlace.Photo] {
        let offsets: [(Double, Double)] = [(0, 0), (0.0001, 0), (0, 0.0001), (-0.0001, 0), (0, -0.0001),
                                           (0.00015, 0.00015), (-0.00015, 0.00015), (0.00015, -0.00015), (-0.00015, -0.00015), (0.0002, 0)]
        return offsets.enumerated().map { index, offset in photo(at(offset.0, offset.1), minutes: Double(index) * 5) }
    }
    private static func sample(_ photo: BlockPlace.Photo) -> RecallPhotoStays.Sample {
        .init(id: photo.id, time: photo.time!, coordinate: photo.coordinate!, accuracyMeters: nil, reader: "")
    }

    @Test func aPhotoFarFromAHotelBlockTakesTheBlocksPlaceOnTheMap() throws {
        let block = Self.hotel()
        for photo in block { #expect(GeoMath.distance(photo.coordinate!, Self.at(0, 0)) <= 30) }
        let merged = Self.photo(Self.at(0, 0.0081), minutes: 52)   // about 900 m east
        #expect(GeoMath.distance(merged.coordinate!, Self.at(0, 0)) > 850)
        let place = try #require(BlockPlace.place(of: block))
        // The place is the one the map stands the block at: its stay's centre, worked out the same way.
        let stay = try #require(RecallPhotoStays.stays(block.map(Self.sample), ownerRuns: [(UUID(), block.map(\.id))]).first)
        #expect(place == stay.centre && place == Self.at(0, 0))
        #expect(BlockPlace.plan(incoming: [merged], into: block) == .toPlace(place, move: [merged.id], offered: []))
        // A photo with no position at all takes it too.
        let blind = Self.photo(nil, minutes: 53)
        #expect(BlockPlace.plan(incoming: [blind], into: block).moves == [blind.id])
    }

    @Test func aPhotoAlreadyAtTheHotelIsLeftAlone() {
        let near = Self.photo(Self.at(0, 0.00036), minutes: 52)   // about 40 m
        #expect(BlockPlace.plan(incoming: [near], into: Self.hotel()) == .nothing)
    }

    @Test func smallBlocksStandAtOnePlaceWithOneStray() throws {
        let a = Self.photo(Self.at(0, 0), minutes: 0), b = Self.photo(Self.at(0.0001, 0), minutes: 5)
        let stray = Self.photo(Self.at(0, 0.0081), minutes: 10)
        // Two photos at the hotel take a third merged in from 900 m away.
        let place = try #require(BlockPlace.place(of: [a, b]))
        #expect(BlockPlace.plan(incoming: [stray], into: [a, b]) == .toPlace(place, move: [stray.id], offered: []))
        // A block of three with that one stray in it still stands at the hotel, at the two that agree.
        let three = try #require(BlockPlace.place(of: [a, b, stray]))
        #expect(GeoMath.distance(three, Self.at(0, 0)) < 20)
        // Two photos far apart agree on nothing.
        #expect(BlockPlace.place(of: [a, stray]) == nil)
        // One located photo says nothing about where a block was.
        #expect(BlockPlace.place(of: [a, Self.photo(nil, minutes: 1)]) == nil)
    }

    @Test func aWalkMovesNothingAndOffersThePlaceAlongItAtThePhotosTime() throws {
        // Every ten minutes 300 m further east.
        let walk = (0..<6).map { Self.photo(Self.at(0, Double($0) * 0.0027), minutes: Double($0) * 10) }
        #expect(BlockPlace.place(of: walk) == nil)
        let stray = Self.photo(Self.at(0.01, 0.004), minutes: 15)   // a kilometre off, taken half way from the 2nd to the 3rd
        guard case .offer(let offers) = BlockPlace.plan(incoming: [stray], into: walk) else { Issue.record("expected an offer"); return }
        let point = try #require(offers[stray.id])
        #expect(abs(point.latitude) < 1e-9 && abs(point.longitude - 0.00405) < 1e-9)
        #expect(BlockPlace.plan(incoming: [stray], into: walk).moves.isEmpty)
        // Before the first photo and after the last, the end photos' places.
        #expect(BlockPlace.point(at: Self.start.addingTimeInterval(-600), along: walk) == walk[0].coordinate)
        #expect(BlockPlace.point(at: Self.start.addingTimeInterval(3 * 3600), along: walk) == walk[5].coordinate)
        // A photo already on the walk at its time is not offered anything.
        let onIt = Self.photo(Self.at(0, 0.0041), minutes: 15)
        #expect(BlockPlace.plan(incoming: [onIt], into: walk) == .nothing)
    }

    @Test func theOwnersMapPlacementOfTheBlockDecides() throws {
        var block = Self.hotel()
        // The owner said the block was taken where its last photo is, 20 m from the middle.
        let chosen = block[9]
        let merged = Self.photo(Self.at(0, 0.0081), minutes: 52)
        #expect(BlockPlace.plan(incoming: [merged], into: block, placement: .at(photoID: chosen.id))
            == .toPlace(try #require(chosen.coordinate), move: [merged.id], offered: []))
        // Also when the chosen photo is the one away from the others: the owner's choice is the place.
        let far = Self.photo(Self.at(0.0081, 0), minutes: 51)
        block.append(far)
        #expect(BlockPlace.place(of: block, placement: .at(photoID: far.id)) == far.coordinate)
        #expect(BlockPlace.plan(incoming: [merged], into: block, placement: .at(photoID: far.id)).moves == [merged.id])
        // A block shown spread is no one place: nothing moves by itself, the place along it is offered.
        #expect(BlockPlace.place(of: Self.hotel(), placement: .spread) == nil)
        guard case .offer = BlockPlace.plan(incoming: [merged], into: Self.hotel(), placement: .spread) else { Issue.record("expected an offer"); return }
    }

    @Test func aPhotoTheOwnerPlacedOrNamedIsOnlyOffered() throws {
        let block = Self.hotel()
        let placed = Self.photo(Self.at(0, 0.0081), minutes: 52, kind: .owner)
        let named = Self.photo(Self.at(0.0081, 0.0081), minutes: 52.5, kind: .named)
        let gps = Self.photo(Self.at(0.0081, 0), minutes: 53)
        let place = try #require(BlockPlace.place(of: block))
        #expect(BlockPlace.plan(incoming: [placed, named, gps], into: block) == .toPlace(place, move: [gps.id], offered: [placed.id, named.id]))
        // A photo the owner placed counts for no block's place, as the map leaves it out of the stay.
        #expect(BlockPlace.place(of: [Self.photo(Self.at(0, 0), minutes: 0), placed]) == nil)
    }

    @Test func anotherWholeStopMergedInIsNotTakenToBeHere() {
        // Ten photos at the hotel and three at a cafe 900 m away, which agree with one another.
        let cafe = (0..<3).map { Self.photo(Self.at(0, 0.0081 + Double($0) * 0.00005), minutes: 60 + Double($0)) }
        guard case .offer(let offers) = BlockPlace.plan(incoming: cafe, into: Self.hotel()) else { Issue.record("expected an offer"); return }
        #expect(offers.count == 3)
        // Two bad fixes that agree on nothing are still noise of the hotel.
        let noise = [Self.photo(Self.at(0, 0.0081), minutes: 60), Self.photo(Self.at(0.0081, 0), minutes: 61)]
        #expect(BlockPlace.plan(incoming: noise, into: Self.hotel()).moves == noise.map(\.id))
    }

    @Test func aMergedRunGoesIntoTheBlockTheOwnerChoseOrTheLargerOne() {
        let small = [UUID()], large = [UUID(), UUID(), UUID()]
        #expect(BlockPlace.mergeSides(small, large, placement: nil) == (incoming: small, block: large))
        #expect(BlockPlace.mergeSides(large, small, placement: nil) == (incoming: small, block: large))
        // Even: the later one goes into the earlier.
        let other = [UUID()]
        #expect(BlockPlace.mergeSides(small, other, placement: nil) == (incoming: other, block: small))
        // The block stands at the owner's photo: its side is the block.
        #expect(BlockPlace.mergeSides(small, large, placement: .at(photoID: small[0])) == (incoming: large, block: small))
    }

    @Test func thePlaceAlongABlockFollowsTheShortWayAcrossTheDateLine() throws {
        let block = [Self.photo(Self.at(0, 179.999), minutes: 0), Self.photo(Self.at(0, -179.999), minutes: 10)]
        let point = try #require(BlockPlace.point(at: Self.start.addingTimeInterval(300), along: block))
        #expect(abs(abs(point.longitude) - 180) < 1e-6)
    }

    // MARK: - Stored as owner placements

    /// The owner placements a block edit writes (ArchiveStore.placeInBlock): the block's place, with the
    /// name the photo had.
    private static func blockPlaces(_ targets: [UUID: GeoCoordinate], names: [UUID: String] = [:]) throws -> [UUID: PhotoPlaceSetting] {
        Dictionary(uniqueKeysWithValues: try targets.map { id, coordinate in
            (id, PhotoPlaceSetting(anchor: try ManualPhotoAnchor(placeName: names[id] ?? "", coordinate: coordinate, radiusMeters: nil,
                reason: LibrarySession.BlockPlacement.reason, originalSHA256: nil)))
        })
    }

    @Test func placementsAreOwnerPlacesThatKeepTheRecordedGPSAndComeBackOnRestore() async throws {
        let fixture = try ArchiveFixture(); defer { fixture.clean() }
        let helper = PhotoGPSEvidenceTests()
        let originals = [
            try helper.photo(fixture, "H1.jpg", time: "2026:06:14 10:00:00", coordinate: (0, 0)),
            try helper.photo(fixture, "H2.jpg", time: "2026:06:14 10:05:00", coordinate: (0.0001, 0)),
            try helper.photo(fixture, "H3.jpg", time: "2026:06:14 10:10:00", coordinate: (0, 0.0001)),
            try helper.photo(fixture, "M.jpg", time: "2026:06:14 10:15:00", coordinate: (0, 0.0081)),
            try helper.photo(fixture, "O.jpg", time: "2026:06:14 10:20:00", coordinate: (0.0081, 0))
        ]
        let hashes = try originals.map { try FileDigest.sha256(of: $0) }
        let (library, trip) = try await helper.trip(fixture)
        let photos = try await library.snapshot().photos
        func id(_ name: String) throws -> UUID { try #require(photos.first { $0.filename == name }).id }
        let merged = try id("M.jpg"), owned = try id("O.jpg")
        let gpsBefore = photos.map { ($0.id, $0.metadata.latitude, $0.metadata.longitude) }
        // The owner placed O somewhere earlier, by hand.
        let ownerPin = Self.at(0.0082, 0)
        let earlier = try await library.setPhotoPlaceAnchor(photoID: owned, expectedRevisionID: nil, placeName: "Synthetic cafe",
            coordinate: ownerPin, radiusMeters: nil, reason: "Synthetic owner place")
        _ = try await library.analyzeTrip(tripID: trip.trip.id, photoEvidence: .exifGPSAndCorrections)
        #expect(try await library.tripWorkspace(tripID: trip.trip.id).isAnalysisStale == false)

        let place = Self.at(0, 0)
        let earlierPlace = try await library.snapshot().temporal.placeSetting(for: owned)
        let previous = try await library.setPhotoPlaces(try Self.blockPlaces([merged: place, owned: place], names: [owned: "Synthetic cafe"]),
            reason: LibrarySession.BlockPlacement.reason)
        #expect(previous[merged] == .recorded && previous[owned] == earlierPlace)
        var temporal = try await library.snapshot().temporal
        for photoID in [merged, owned] {
            let anchor = try #require(temporal.locationRevision(for: photoID)?.manualAnchor)
            #expect(anchor.coordinate == place && anchor.reason == LibrarySession.BlockPlacement.reason)
        }
        // The route takes them as the owner's places and is worked out again.
        let workspace = try await library.tripWorkspace(tripID: trip.trip.id)
        let moment = try #require(workspace.photos.first { $0.id == merged })
        #expect(moment.coordinate == place && moment.locationBasis == .humanAnchor && workspace.isAnalysisStale)

        // Restored: M stands at its own GPS again, O at the owner's earlier place.
        _ = try await library.setPhotoPlaces(previous, reason: "Synthetic undo")
        temporal = try await library.snapshot().temporal
        let after = try await library.snapshot().photos
        #expect(temporal.locationRevision(for: merged)?.manualAnchor == nil)
        #expect(temporal.mapPosition(for: try #require(after.first { $0.id == merged })).basis == .embedded)
        #expect(temporal.locationRevision(for: owned)?.manualAnchor == earlier.manualAnchor)
        let restored = try await library.tripWorkspace(tripID: trip.trip.id)
        #expect(restored.photos.first { $0.id == merged }?.coordinate == Self.at(0, 0.0081))
        #expect(restored.photos.first { $0.id == owned }?.coordinate == ownerPin)
        // The photos' recorded GPS, the GPS evidence and the originals are untouched.
        #expect(after.map { ($0.id, $0.metadata.latitude, $0.metadata.longitude) }.elementsEqual(gpsBefore) { $0 == $1 })
        #expect(temporal.points.isEmpty)
        #expect(try originals.map { try FileDigest.sha256(of: $0) } == hashes)
    }

    @Test func undoingAPlacementOverANameKeepsTheNameAndThePositionUnderIt() async throws {
        let fixture = try ArchiveFixture(); defer { fixture.clean() }
        let helper = PhotoGPSEvidenceTests()
        _ = try helper.photo(fixture, "N.jpg", time: "2026:06:14 10:15:00", coordinate: (0, 0.0081))
        let (library, _) = try await helper.trip(fixture)
        let photo = try #require(try await library.snapshot().photos.first)
        // A name given without moving the photo.
        let label = try await library.setPhotoPlaceAnchor(photoID: photo.id, expectedRevisionID: nil, placeName: "Synthetic lobby",
            coordinate: nil, radiusMeters: nil, reason: "Synthetic name")
        #expect(label.isNameOnlyAssociation)
        // The name does not move the photo: map and route still use its recorded GPS.
        #expect(try await library.snapshot().temporal.mapPosition(for: photo).coordinate == Self.at(0, 0.0081))
        let previous = try await library.setPhotoPlaces(try Self.blockPlaces([photo.id: Self.at(0, 0)], names: [photo.id: "Synthetic lobby"]),
            reason: LibrarySession.BlockPlacement.reason)
        var temporal = try await library.snapshot().temporal
        #expect(temporal.mapPosition(for: photo).coordinate == Self.at(0, 0))
        // The name the owner gave stays with the photo at its new place.
        #expect(temporal.locationRevision(for: photo.id)?.manualAnchor?.placeName == "Synthetic lobby")
        _ = try await library.setPhotoPlaces(previous, reason: "Synthetic undo")
        temporal = try await library.snapshot().temporal
        #expect(temporal.locationRevision(for: photo.id)?.isNameOnlyAssociation == true)
        #expect(temporal.locationRevision(for: photo.id)?.manualAnchor?.placeName == "Synthetic lobby")
        #expect(temporal.mapPosition(for: photo).coordinate == Self.at(0, 0.0081))
    }

    @Test func aPhotoOfAnOldBlockFarFromTheRestIsTheOnlyOneSettled() throws {
        let block = Self.hotel()
        let far = Self.photo(Self.at(0, 0.0 + 0.1670), minutes: 52)   // about 18.6 km east
        #expect(GeoMath.distance(far.coordinate!, Self.at(0, 0)) > 18_000)
        #expect(BlockPlace.loosePhotos(in: block + [far]) == [far.id])
        // Without a reading of its own, or near the rest, it is not loose.
        #expect(BlockPlace.loosePhotos(in: block + [Self.photo(nil, minutes: 53)]).isEmpty)
        #expect(BlockPlace.loosePhotos(in: block + [Self.photo(Self.at(0, 0.0081), minutes: 53)]).isEmpty)   // about 900 m: the map still reads one place
        // The owner's own placement or name is never moved by it, and a block shown spread moves nothing.
        #expect(BlockPlace.loosePhotos(in: block + [Self.photo(far.coordinate, minutes: 52, kind: .owner)]).isEmpty)
        #expect(BlockPlace.loosePhotos(in: block + [Self.photo(far.coordinate, minutes: 52, kind: .named)]).isEmpty)
        #expect(BlockPlace.loosePhotos(in: block + [far], placement: .spread).isEmpty)
        // An app estimate far from the block counts as the app's own reading too.
        let estimated = Self.photo(far.coordinate, minutes: 52, kind: .estimate)
        #expect(BlockPlace.loosePhotos(in: block + [estimated]) == [estimated.id])
    }

    @Test func aWalkedBlockOrAnotherStopMergedInIsNotSettledAsLoosePhotos() throws {
        let block = Self.hotel()
        // Three photos of ten away from the hotel: more than a stray fix or two, so they are a walk, not strays.
        let walk = (0..<3).map { Self.photo(Self.at(0, 0.05 + Double($0) * 0.05), minutes: 60 + Double($0)) }
        #expect(BlockPlace.loosePhotos(in: block + walk).isEmpty)
        // Two that agree on a place of their own are another stop that was merged in, not photos taken here.
        let stop = (0..<2).map { Self.photo(Self.at(0.3, 0.3 + Double($0) * 0.0001), minutes: 60 + Double($0)) }
        #expect(BlockPlace.loosePhotos(in: block + stop + block.map { Self.photo($0.coordinate, minutes: 70) }).isEmpty)
        // A block the photos of which do not agree on one place has none to take.
        #expect(BlockPlace.loosePhotos(in: walk).isEmpty)
    }
}
