import Foundation
import Testing

@testable import JourneyCore

/// An estimated photo stays between the photos it was estimated from when the map stands those
/// photos on the road it draws. Synthetic positions only.
struct PhotoEstimateFollowingTests {
  private let start = Date(timeIntervalSince1970: 4_000_000)
  private func time(_ minutes: Double) -> Date { start.addingTimeInterval(minutes * 60) }
  private func located(_ minutes: Double, _ latitude: Double, _ longitude: Double,
    basis: TripPhotoMoment.LocationBasis = .embedded) throws -> TripPhotoMoment {
    TripPhotoMoment(photoID: UUID(), time: time(minutes), coordinate: try GeoCoordinate(latitude: latitude, longitude: longitude),
      locationBasis: basis, clockRevisionID: nil, locationRevisionID: nil)
  }
  private func unlocated(_ minutes: Double) -> TripPhotoMoment {
    TripPhotoMoment(photoID: UUID(), time: time(minutes), coordinate: nil, locationBasis: .unknown, clockRevisionID: nil, locationRevisionID: nil)
  }
  private func metadata(camera: String) -> PhotoMetadata {
    PhotoMetadata(capturedAt: nil, timezoneOffset: nil, camera: camera, lens: nil, width: 1, height: 1, orientation: 1, latitude: nil, longitude: nil)
  }

  @Test func anEstimateBetweenTwoMovedPhotosStaysBetweenThemAtItsMoment() throws {
    let before = try located(0, 10.0000, 20.0000), after = try located(20, 10.0040, 20.0000)
    let camera = unlocated(5)
    let placements = PhotoFixFusion.anchoredPlacements([before, after, camera]) { _ in nil }
    let placement = try #require(placements[camera.id])
    #expect(placement.from?.id == before.id && placement.to?.id == after.id && placement.fraction == 0.25)
    // A drawn road stood both phone photos thirty-odd metres east, on the road.
    let movedBefore = try GeoCoordinate(latitude: 10.0000, longitude: 20.0003)
    let movedAfter = try GeoCoordinate(latitude: 10.0040, longitude: 20.0003)
    let followed = PhotoFixFusion.following(placements, moved: [before.id: movedBefore, after.id: movedAfter])
    let expected = try #require(GeoMath.interpolate(movedBefore, movedAfter, fraction: 0.25))
    #expect(followed[camera.id] == expected)
    #expect(GeoMath.distance(try #require(followed[camera.id]), try GeoCoordinate(latitude: 10.0010, longitude: 20.0003)) < 1)
    // Only one of the two moved: the estimate is made from that one's new place and the other's record.
    let one = PhotoFixFusion.following(placements, moved: [after.id: movedAfter])
    #expect(one[camera.id] == GeoMath.interpolate(try #require(before.coordinate), movedAfter, fraction: 0.25))
  }

  @Test func anEstimateIsNotMadeFromAPhotoNobodyCouldHaveReached() throws {
    // Readings at 0 and 20 minutes, one at 4 minutes judged unreachable, a photo with no GPS at 5.
    let before = try located(0, 10.0000, 20.0000), away = try located(4, 10.0008, 20.0000), after = try located(20, 10.0040, 20.0000)
    let camera = unlocated(5)
    let photos = [before, away, after, camera]
    #expect(PhotoFixFusion.anchoredPlacements(photos) { _ in nil }[camera.id]?.from?.id == away.id)
    let remade = try #require(PhotoFixFusion.anchoredPlacements(photos, unreachable: [away.id]) { _ in nil }[camera.id])
    #expect(remade.from?.id == before.id && remade.to?.id == after.id && remade.fraction == 0.25)
    // Nothing unreachable among its readings: the estimate is as before.
    #expect(PhotoFixFusion.anchoredPlacements(photos, unreachable: [UUID()]) { _ in nil } == PhotoFixFusion.anchoredPlacements(photos) { _ in nil })
  }

  private func fix(_ minutes: Double, _ latitude: Double, _ longitude: Double, _ camera: String) throws -> PhotoFixFusion.Fix {
    .init(id: UUID(), time: time(minutes), coordinate: try GeoCoordinate(latitude: latitude, longitude: longitude), camera: camera)
  }

  @Test func aDeviceSeenFarAwayWhileTheTravellerWasHereIsNotTheTravellers() throws {
    // The traveller's phone at one place; a second device two seconds after one of its photos
    // thousands of kilometres away, so not with the traveller; later that device far away again,
    // hours from the traveller's photos on either side; and once beside the traveller.
    let own = try stride(from: 0.0, through: 600, by: 30).map { try fix($0, 10, 20, "A") } + [try fix(1200, 10, 20, "A"), try fix(3000, 10, 20, "A")]
    let proof = try fix(600 + 2.0 / 60, 40, -80, "B"), later = try fix(1500, 40, -80, "B"), beside = try fix(100, 10.001, 20, "B")
    let all = own + [proof, later, beside]
    let unreachable = PhotoFixFusion.unreachable(all)
    #expect(unreachable == [proof.id, later.id])
    // On place and time alone the later one could have been a journey there and back.
    let ordered = all.sorted { $0.time < $1.time }
    let alone = RecallConnectorBuilder.impossibleExcursions(ordered.map { .init(time: $0.time, coordinate: $0.coordinate) }).map { ordered[$0.index].id }
    #expect(alone.contains(proof.id) && !alone.contains(later.id))
    // One device only: nothing is anyone else's.
    #expect(PhotoFixFusion.unreachable(own).isEmpty)
  }

  @Test func theTravellersOwnPhotosAmongAnotherDevicesFarAwayAreKept() throws {
    // The other device is shown elsewhere once; later it records a far place before and after a
    // few of the traveller's photos. Those are the traveller's, not an excursion from the far place.
    let own = try stride(from: 0.0, through: 300, by: 10).map { try fix($0, 10, 20, "A") }
    let proof = try fix(100 + 2.0 / 60, 40, -80, "B")
    let far = try [1000.0, 1060, 1120, 1145, 1150, 1155, 1160].map { try fix($0, 40, -80, "B") }
    let mine = try [1130.0, 1133, 1140].map { try fix($0, 10, 20, "A") } + [try fix(3500, 10, 20, "A")]
    let all = own + [proof] + far + mine
    let ordered = all.sorted { $0.time < $1.time }
    let alone = Set(RecallConnectorBuilder.impossibleExcursions(ordered.map { .init(time: $0.time, coordinate: $0.coordinate) }).map { ordered[$0.index].id })
    #expect(mine.prefix(3).allSatisfy { alone.contains($0.id) })
    let unreachable = PhotoFixFusion.unreachable(all)
    #expect(unreachable == Set([proof.id] + far.map(\.id)))
  }

  @Test func photosWithoutADeviceLabelAreNoTravellersDevice() throws {
    // The same photos as a device seen far away, but most of them carry no device label: the one
    // named device is the traveller's, so none of its photos is judged by the unnamed ones.
    let unnamed = try stride(from: 0.0, through: 600, by: 30).map { try fix($0, 10, 20, "") } + [try fix(1200, 10, 20, ""), try fix(3000, 10, 20, "")]
    let proof = try fix(600 + 2.0 / 60, 40, -80, "B"), later = try fix(1500, 40, -80, "B"), beside = try fix(100, 10.001, 20, "B")
    #expect(PhotoFixFusion.unreachable(unnamed + [proof, later, beside]) == [proof.id])
  }

  @Test func aPhotoTheOwnerKeptKeepsItsBurstAndProvesNothingAgainstItsDevice() throws {
    // Three photos within two minutes fifty kilometres off, between two at one place.
    let home = try [fix(0, 10, 20, "A"), fix(1, 10, 20.0001, "A"), fix(10, 10, 20.0002, "A"), fix(11, 10, 20.0003, "A")]
    let burst = try [fix(5, 10.45, 20, "A"), fix(5.5, 10.4501, 20, "A"), fix(6, 10.4502, 20, "A")]
    #expect(PhotoFixFusion.unreachable(home + burst) == Set(burst.map(\.id)))
    // The owner kept one: the burst is one place, and it stays as the route keeps it.
    #expect(PhotoFixFusion.unreachable(home + burst, pinned: [burst[1].id]).isEmpty)
    // A far photo the owner kept does not make its device someone else's.
    let own = try stride(from: 0.0, through: 600, by: 30).map { try fix($0, 10, 20, "A") } + [try fix(1200, 10, 20, "A"), try fix(3000, 10, 20, "A")]
    let proof = try fix(600 + 2.0 / 60, 40, -80, "B"), later = try fix(1500, 40, -80, "B")
    #expect(PhotoFixFusion.unreachable(own + [proof, later]) == [proof.id, later.id])
    #expect(PhotoFixFusion.unreachable(own + [proof, later], pinned: [proof.id]).isEmpty)
  }

  @Test func aCameraThatKeptAnOldPlaceIsJudgedWhereItIsPlacedNotWhereItWasLeft() throws {
    // The phone rides 350 km north over three and a quarter hours and stays there; a second camera
    // keeps stamping the departure, to the metre, every 21 minutes. A day later that camera alone
    // takes two photos a thousand kilometres on, hours from the phone's photos either side.
    let speed = 350_000.0 / (195 * 60), metresPerDegree = 111_195.0
    let phone = try stride(from: 0.0, through: 300, by: 3).enumerated().map { step, minute in
      try fix(minute, 10 + min(minute, 195) * 60 * speed / metresPerDegree, 20 + Double(step) * 0.00002, "Phone")
    }
    let north = 10 + 350_000 / metresPerDegree
    let frozen = try stride(from: 1.5, through: 300, by: 21).map { try fix($0, 10, 20, "Camera") }
    let later = try [fix(1000, north, 20.01, "Phone"), fix(1600, north, 20.02, "Phone"), fix(1603, north, 20.021, "Phone")]
    let away = try [fix(1300, north + 9, 20, "Camera"), fix(1305, north + 9.001, 20, "Camera")]
    let fixes = phone + frozen + later + away
    // Read with the frozen readings where they were recorded, the camera looks like someone else's.
    #expect(PhotoFixFusion.unreachable(fixes).isSuperset(of: away.map(\.id)))
    // They are set aside and placed by the phone, so they are no proof: the camera's own later photos stay.
    let aside = PhotoFixFusion.setAside(fixes)
    #expect(frozen.filter { $0.time.timeIntervalSince(start) >= 200 * 60 }.allSatisfy { aside.contains($0.id) })
    let elsewhere = PhotoFixFusion.elsewhere(fixes, trusted: [], confirmed: [])
    #expect(elsewhere.isDisjoint(with: away.map(\.id)) && elsewhere.isDisjoint(with: (phone + later).map(\.id)))
  }

  @Test func aReceivedPhoneFrozenAtAFarHomeIsStillElsewhere() throws {
    // The traveller's phone walks slowly every three minutes; a received phone stamps one cached
    // place five thousand kilometres away on three photos two minutes apart.
    let phone = try stride(from: 0.0, through: 60, by: 3).map { try fix($0, 10 + $0 * 0.00002, 20, "Phone") }
    let home = try [20.0, 22, 24].map { try fix($0, 55, 20, "Friend") }
    let fixes = phone + home
    // The frozen run is set aside, but no ground vehicle reaches that place from the phone since it froze.
    #expect(PhotoFixFusion.setAside(fixes).isSuperset(of: home.map(\.id)))
    let elsewhere = PhotoFixFusion.elsewhere(fixes, trusted: [], confirmed: [])
    #expect(elsewhere == Set(home.map(\.id)))
  }

  @Test func aCameraThatKeptTheDepartureAfterAFlightLeavesThePhonesAtTheArrival() throws {
    // Two phones and a linked camera photograph the departure, fly 550 km in an hour, and the camera
    // keeps stamping the departure for an hour after landing. Later the camera finds the arrival too,
    // and at the trip's end one phone alone records a long-haul landing.
    let metresPerDegree = 111_195.0, arrival = 10 + 550_000 / metresPerDegree
    let departure = try stride(from: 0.0, through: 60, by: 3).flatMap { minute in
      try ["A", "B", "Camera"].enumerated().map { try fix(minute + Double($0.offset) * 0.3, 10 + minute * 0.00001, 20, $0.element) }
    }
    let landed = try stride(from: 120.0, through: 300, by: 5).flatMap { minute in
      try [fix(minute, arrival + minute * 0.00001, 20, "A"), fix(minute + 1, arrival + minute * 0.00001, 20.001, "B")]
    }
    let frozen = try stride(from: 125.0, through: 185, by: 6).map { try fix($0, 10 + 60 * 0.00001, 20, "Camera") }
    let found = try [400.0, 420].map { try fix($0, arrival + 0.01, 20.002, "Camera") }
    let home = try [2000.0, 2003, 2010].map { try fix($0, 50, 20, "A") }
    let fixes = departure + landed + frozen + found + home
    #expect(PhotoFixFusion.setAside(fixes).isSuperset(of: frozen.map(\.id)))
    // The camera froze among the phones, so its departure stamps are no proof that they were elsewhere.
    let elsewhere = PhotoFixFusion.elsewhere(fixes, trusted: [], confirmed: [])
    #expect(elsewhere.isDisjoint(with: (landed + home).map(\.id)))
    #expect(elsewhere.isDisjoint(with: frozen.map(\.id)))
  }

  @Test func anEstimateTakenFromOneNearbyPhotoStandsWhereThatPhotoStands() throws {
    let before = try located(0, 10.0000, 20.0000), later = try located(120, 10.5, 20.5)
    let camera = unlocated(3)
    let placements = PhotoFixFusion.anchoredPlacements([before, later, camera]) { _ in nil }
    #expect(placements[camera.id]?.from?.id == before.id && placements[camera.id]?.to == nil)
    let moved = try GeoCoordinate(latitude: 10.0001, longitude: 20.0002)
    #expect(PhotoFixFusion.following(placements, moved: [before.id: moved])[camera.id] == moved)
  }

  @Test func aSetAsideReadingFollowsTheWitnessesItWasPlacedBetween() throws {
    // A linked camera repeats one old position while the phone walks on.
    let phone = try [(0.0, 10.0000), (5, 10.0018), (11, 10.0026), (26, 10.0038), (34, 10.0042)].map { try located($0.0, $0.1, 20.0000) }
    let frozen = try [11.0, 13, 15, 18, 21, 27, 32].map { try located($0, 10.0006, 20.0000) }
    let cameras = Dictionary(uniqueKeysWithValues: phone.map { ($0.id, "Phone") } + frozen.map { ($0.id, "Camera") })
    let placements = PhotoFixFusion.anchoredPlacements(phone + frozen) { id in cameras[id].map { metadata(camera: $0) } }
    let middle = try #require(placements[frozen[3].id])
    let from = try #require(middle.from), to = try #require(middle.to)
    var moved: [UUID: GeoCoordinate] = [:]
    for anchor in [from, to] { moved[anchor.id] = try GeoCoordinate(latitude: anchor.coordinate.latitude, longitude: 20.0004) }
    let followed = try #require(PhotoFixFusion.following(placements, moved: moved)[frozen[3].id])
    #expect(followed == GeoMath.interpolate(try #require(moved[from.id]), try #require(moved[to.id]), fraction: middle.fraction))
    #expect(followed != middle.coordinate)
  }

  @Test func aPhotoTheOwnerPlacedOrKeptIsNotAnEstimateAndNeverFollows() throws {
    // A linked camera repeats one old position while the phone walks on: its readings are set aside.
    let phone = try [(0.0, 10.0000), (5, 10.0018), (11, 10.0026), (26, 10.0038), (34, 10.0042)].map { try located($0.0, $0.1, 20.0000) }
    let frozen = try [11.0, 13, 15, 18, 21, 27, 32].map { try located($0, 10.0006, 20.0000) }
    let placedByHand = try located(16, 10.0100, 20.0100, basis: .humanAnchor)
    let cameras = Dictionary(uniqueKeysWithValues: phone.map { ($0.id, "Phone") } + frozen.map { ($0.id, "Camera") })
    let photos = phone + frozen + [placedByHand]
    let kept = frozen[3]
    // Without the owner's choice the set-aside reading is estimated; kept as recorded, it is not.
    let automatic = PhotoFixFusion.anchoredPlacements(photos) { id in cameras[id].map { metadata(camera: $0) } }
    #expect(automatic[kept.id] != nil && automatic[placedByHand.id] == nil)
    let placements = PhotoFixFusion.anchoredPlacements(photos, trusted: [kept.id]) { id in cameras[id].map { metadata(camera: $0) } }
    #expect(placements[placedByHand.id] == nil && placements[kept.id] == nil)
    var moved: [UUID: GeoCoordinate] = [:]
    for photo in phone { moved[photo.id] = try GeoCoordinate(latitude: try #require(photo.coordinate).latitude, longitude: 20.0004) }
    let followed = PhotoFixFusion.following(placements, moved: moved)
    #expect(followed[placedByHand.id] == nil && followed[kept.id] == nil)
  }

  @Test func anEstimateNotMadeFromNeighbouringPhotosStaysWhereItIs() throws {
    let anchorID = UUID(), photo = UUID()
    let place = try GeoCoordinate(latitude: 10.2, longitude: 20.2)
    // A place from a scene or an area, with no neighbouring readings behind it.
    let placements = [photo: PhotoFixFusion.Placement(coordinate: place, from: nil, to: nil, fraction: 0)]
    #expect(PhotoFixFusion.following(placements, moved: [anchorID: try GeoCoordinate(latitude: 10.21, longitude: 20.21)])[photo] == place)
  }

  @Test func withNothingMovedEveryEstimateIsExactlyAsBefore() throws {
    let photos = try [located(0, 10.0000, 20.0000), unlocated(4), located(10, 10.0020, 20.0010), unlocated(13),
                      located(30, 10.0030, 20.0020), unlocated(31), unlocated(500)]
    let placements = PhotoFixFusion.anchoredPlacements(photos) { _ in nil }
    let plain = PhotoFixFusion.placements(photos) { _ in nil }
    #expect(plain.count == 3 && placements.mapValues(\.coordinate) == plain)
    #expect(PhotoFixFusion.following(placements, moved: [:]) == plain)
    // A move of a photo no estimate was made from changes nothing either.
    let unrelated = [UUID(): try GeoCoordinate(latitude: 11, longitude: 21)]
    #expect(PhotoFixFusion.following(placements, moved: unrelated) == plain)
  }

  @Test func anEstimateWhoseReadingsAreNotMovedIsUnchangedWhenOthersMove() throws {
    let a = try located(0, 10.0000, 20.0000), b = try located(20, 10.0040, 20.0000)
    let c = try located(600, 10.5000, 20.5000), d = try located(620, 10.5040, 20.5000)
    let first = unlocated(5), second = unlocated(605)
    let placements = PhotoFixFusion.anchoredPlacements([a, b, c, d, first, second]) { _ in nil }
    let followed = PhotoFixFusion.following(placements, moved: [a.id: try GeoCoordinate(latitude: 10.0000, longitude: 20.0003)])
    #expect(followed[second.id] == placements[second.id]?.coordinate)
    #expect(followed[first.id] != placements[first.id]?.coordinate)
  }
}
