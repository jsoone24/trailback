import Foundation
import Testing

@testable import JourneyCore

struct PhotoFixFusionTests {
  private func fix(_ minutes: Double, _ latitude: Double, _ longitude: Double, _ camera: String) throws -> PhotoFixFusion.Fix {
    .init(id: UUID(), time: Date(timeIntervalSince1970: 3_000_000 + minutes * 60),
      coordinate: try GeoCoordinate(latitude: latitude, longitude: longitude), camera: camera)
  }

  /// A synthetic walk: a linked camera repeats one old position for twenty-one minutes while a
  /// phone moves several hundred metres away.
  @Test func aFrozenCameraContradictedByMovingPhonesIsSetAsideWithTheirPosition() throws {
    let phone = [try fix(0, 10.00000, 20.00000, "Phone"), try fix(5, 9.99820, 20.00050, "Phone"),
                 try fix(11, 9.99740, 20.00090, "Phone"), try fix(26, 9.99620, 20.00220, "Phone"),
                 try fix(34, 9.99580, 20.00290, "Phone")]
    let camera = try [11.0, 13, 15, 18, 21, 27, 32].map { try fix($0, 9.99940, 20.00000, "Camera") }
    let stale = PhotoFixFusion.staleFixes((phone + camera).shuffled())
    // Every repeated camera reading more than about a hundred metres from the phones is set aside.
    #expect(Set(stale.map(\.id)) == Set(camera.map(\.id)))
    #expect(stale.allSatisfy { $0.runCount == 7 && $0.runSeconds == 21 * 60 && $0.offsetMeters >= 120 })
    // The estimate lies between the two phone witnesses, not at the frozen coordinate.
    let middle = try #require(stale.first { $0.id == camera[3].id })
    #expect(middle.before == phone[2].id && middle.after == phone[3].id)
    #expect(middle.estimate.latitude < 9.99740 && middle.estimate.latitude > 9.99620)
  }

  /// More readings than are read in turn, over several cameras: the frozen camera beside moving phones
  /// of the test above, again and again, each time somewhere else.
  @Test func frozenRunsOfCamerasSideBySideAreThoseReadInTurn() throws {
    var fixes: [PhotoFixFusion.Fix] = []
    for block in 0...(PhotoFixFusion.sideBySideStaleReadings / 12) {
      let start = Double(block) * 100, east = Double(block) * 0.01, phone = "Phone\(block % 3)", camera = "Camera\(block % 3)"
      fixes += [try fix(start, 10.00000, 20.00000 + east, phone), try fix(start + 5, 9.99820, 20.00050 + east, phone),
                try fix(start + 11, 9.99740, 20.00090 + east, phone), try fix(start + 26, 9.99620, 20.00220 + east, phone),
                try fix(start + 34, 9.99580, 20.00290 + east, phone)]
      fixes += try [11.0, 13, 15, 18, 21, 27, 32].map { try fix(start + $0, 9.99940, 20.00000 + east, camera) }
    }
    #expect(fixes.count >= PhotoFixFusion.sideBySideStaleReadings)
    let inTurn = PhotoFixFusion.staleFixes(fixes, width: 1)
    let sideBySide = PhotoFixFusion.staleFixes(fixes, width: 4)
    #expect(inTurn == sideBySide)
    #expect(inTurn.count > 1_000)
  }

  /// Many photos without a position, in several runs: near readings, far from any, and on a long flight.
  @Test func photosPlacedByTimeSideBySideArePlacedAsInTurn() throws {
    var trusted: [PhotoFixFusion.Fix] = []
    for step in 0..<200 { trusted.append(try fix(Double(step) * 3, 10.0 + Double(step) * 0.0003, 20.0, "Phone")) }
    // Ten hours gate to gate on a very long flight (as in `TransportGapTests`), then a walk there.
    for step in 0..<200 { trusted.append(try fix(597 + 600 + Double(step) * 3, -51.00 + Double(step) * 0.0003, 81.00, "Phone")) }
    let unlocated = (0..<2_000).map { step in
      (id: UUID(), time: Date(timeIntervalSince1970: 3_000_000 + Double(step) * 1.2 * 60))
    }
    let inTurn = PhotoFixFusion.timePlacements(unlocated: unlocated, trusted: trusted, width: 1)
    let sideBySide = PhotoFixFusion.timePlacements(unlocated: unlocated, trusted: trusted, width: 4)
    #expect(inTurn == sideBySide)
    #expect(inTurn.count > 500)
    #expect(inTurn.values.contains { $0.onFlightPath })
  }

  @Test func aPhotoWithoutAPositionTakesASharpReadingAMinuteAwayOverABroadOneAtTheMoment() throws {
    let t = Date(timeIntervalSince1970: 3_000_000)
    let sharp = PhotoFixFusion.Fix(id: UUID(), time: t.addingTimeInterval(-50), coordinate: try GeoCoordinate(latitude: 36.0, longitude: -111.0),
      camera: "Phone", accuracyMeters: 10)
    let broad = PhotoFixFusion.Fix(id: UUID(), time: t, coordinate: try GeoCoordinate(latitude: 36.0017, longitude: -111.0), camera: "Phone",
      accuracyMeters: 750)
    let later = PhotoFixFusion.Fix(id: UUID(), time: t.addingTimeInterval(120), coordinate: try GeoCoordinate(latitude: 36.0001, longitude: -111.0),
      camera: "Phone", accuracyMeters: 20)
    let photo = UUID()
    let placed = try #require(PhotoFixFusion.timePlacements(unlocated: [(photo, t.addingTimeInterval(1))], trusted: [sharp, broad, later])[photo])
    #expect(GeoMath.distance(placed.coordinate, sharp.coordinate) < 20)
    #expect(placed.from?.id == sharp.id && placed.to?.id == later.id)
    // Alone, the broad reading is still a witness.
    let alone = try #require(PhotoFixFusion.timePlacements(unlocated: [(photo, t.addingTimeInterval(1))], trusted: [broad])[photo])
    #expect(alone.coordinate == broad.coordinate)
  }

  @Test func aCameraThatStaysPutWithTheTravellerIsBelieved() throws {
    // The phone confirms the traveller really stayed within a few dozen metres.
    let phone = [try fix(0, 9.99940, 20.00005, "Phone"), try fix(10, 9.99945, 19.99995, "Phone"), try fix(20, 9.99938, 20.00003, "Phone")]
    let camera = try [1.0, 5, 12, 18].map { try fix($0, 9.99940, 20.00000, "Camera") }
    #expect(PhotoFixFusion.staleFixes(phone + camera).isEmpty)
  }

  @Test func disagreementWithoutAFrozenRunIsNotOverruled() throws {
    // Two cameras a kilometre apart, each with its own changing positions: possibly two people.
    let one = try (0..<6).map { try fix(Double($0) * 3, 10.000 + Double($0) * 0.0002, 20.000, "A") }
    let two = try (0..<6).map { try fix(Double($0) * 3 + 1, 10.010 + Double($0) * 0.0002, 20.000, "B") }
    #expect(PhotoFixFusion.staleFixes(one + two).isEmpty)
  }

  @Test func aCameraOnATrainThatKeptTheStationIsPlacedWhereThePhoneOnBoardWas() throws {
    // The camera's place at the station, repeated an hour and a half later on board; a phone on the
    // train is 195 km on, seven and nine minutes before those photos; the camera's next fresh reading,
    // twenty minutes on, is 63 km beyond the phone: on the train's way, not the station's.
    let station = try fix(-90, 10.8000, 20.04, "Camera")
    let onBoard = try [10.0, 12.5].map { try fix($0, 10.8000, 20.04, "Camera") }
    let phone = try fix(3.35, 9.0400, 20.04, "Phone")
    let fresh = try fix(32, 8.4700, 20.04, "Camera")
    let stale = PhotoFixFusion.staleFixes([station, phone, fresh] + onBoard)
    #expect(Set(stale.map(\.id)) == Set(onBoard.map(\.id)))
    #expect(stale.allSatisfy { $0.estimate == phone.coordinate && $0.radiusMeters > TripAnalyzer.maximumRouteAnchorUncertaintyMeters })
    // Another person's phone far away: the camera's next reading stays by its own place, so nothing moves.
    let home = try fix(32, 10.7900, 20.04, "Camera")
    #expect(PhotoFixFusion.staleFixes([station, phone, home] + onBoard).isEmpty)
    // And with no fresh reading of the camera's own, a far witness minutes away decides nothing.
    #expect(PhotoFixFusion.staleFixes([station, phone] + onBoard).isEmpty)
  }

  @Test func aCameraThatLostItsPhoneForHoursIsPlacedBetweenThePhonesAroundEachPhoto() throws {
    // The camera kept a park's place to the metre from 0 to 190 minutes; the phones went across town.
    let park = try [0.0, 9, 60, 120, 184, 184.05].map { try fix($0, 10.0000, 20.0000, "Camera") }
    let phones = [try fix(1, 9.9999, 20.0001, "Phone"), try fix(50, 9.9850, 20.0200, "Phone"),
                  try fix(158, 9.9800, 20.0300, "Phone"), try fix(190, 9.9700, 20.0400, "Other phone")]
    let stale = PhotoFixFusion.staleFixes(park + phones)
    let bus = try #require(stale.first { $0.id == park[4].id })
    // 26 minutes after one phone and 6 before the other: on the way between them, near the later one.
    #expect(bus.before == phones[2].id && bus.after == phones[3].id)
    #expect(GeoMath.distance(bus.estimate, phones[3].coordinate) < GeoMath.distance(bus.estimate, phones[2].coordinate))
    // The first photos of the run, with the phone beside them, stay where they are.
    #expect(!stale.contains { $0.id == park[0].id || $0.id == park[1].id })
    // The camera's own next reading back at the park: its holder stayed, nothing long-frozen moves.
    let back = try fix(200, 9.9996, 20.0003, "Camera")
    #expect(!PhotoFixFusion.staleFixes(park + phones + [back]).contains { $0.id == park[4].id })
  }

  @Test func aFrozenPhotoBetweenTwoOfItsRunThatWerePlacedAwayIsPlacedToo() throws {
    // The camera keeps the place it had at the start (P) for 33 minutes. The phone is at P first,
    // then 280 m south (Q) from 9 to 15 minutes, then about 560 m east of P (R) at 37 minutes.
    let camera = try [0.0, 3, 11, 11.25, 11.5, 16, 22, 33].map { try fix($0, 10.0000, 20.0000, "Camera") }
    let phone = [try fix(1, 9.9999, 20.0001, "Phone"), try fix(9, 9.9975, 20.0000, "Phone"), try fix(10, 9.9975, 20.0001, "Phone"),
                 try fix(15, 9.9975, 20.0000, "Phone"), try fix(37, 9.9990, 20.0050, "Phone")]
    let stale = PhotoFixFusion.staleFixes(camera + phone)
    // 16 minutes goes to Q and 33 to R; 22, seven minutes from either phone reading, goes between them.
    let between = try #require(stale.first { $0.id == camera[6].id })
    #expect(between.before == phone[3].id && between.after == phone[4].id)
    #expect(GeoMath.distance(between.estimate, camera[6].coordinate) >= 120)
    #expect(stale.contains { $0.id == camera[5].id } && stale.contains { $0.id == camera[7].id })
    // The first photos, with the phone beside them, stay.
    #expect(!stale.contains { $0.id == camera[0].id || $0.id == camera[1].id })
    // The phone back at P at 20 minutes: the camera's place there was right again, so 22 stays.
    let back = try fix(20, 9.9998, 20.0001, "Phone")
    #expect(!PhotoFixFusion.staleFixes(camera + phone + [back]).contains { $0.id == camera[6].id })
  }

  @Test func aFrozenRunWithNoOtherCameraNearbyInTimeIsLeftAlone() throws {
    let camera = try [0.0, 4, 9, 15].map { try fix($0, 9.99940, 20.00000, "Camera") }
    let later = [try fix(120, 9.98800, 20.02000, "Phone")]
    #expect(PhotoFixFusion.staleFixes(camera + later).isEmpty)
    #expect(PhotoFixFusion.staleFixes(camera).isEmpty)
  }

  private func fix(_ minutes: Double, _ latitude: Double, _ longitude: Double, _ camera: String, error: Double?) throws -> PhotoFixFusion.Fix {
    .init(id: UUID(), time: Date(timeIntervalSince1970: 3_000_000 + minutes * 60),
      coordinate: try GeoCoordinate(latitude: latitude, longitude: longitude), camera: camera, accuracyMeters: error)
  }

  /// A phone that has just landed places itself tens of kilometres away and records an error of
  /// 120 km; forty minutes later it has a real reading at the airport.
  @Test func aRoughGuessIsOfferedThePreciseReadingInsideItsStatedError() throws {
    let guesses = [try fix(0, 10.0400, 20.0300, "Phone", error: 120_000), try fix(2, 9.8900, 20.0900, "Phone", error: 120_000),
                   try fix(7, 9.8899, 20.0901, "Phone", error: 120_000), try fix(11, 9.8899, 20.0901, "Phone", error: 120_000)]
    let airport = try fix(40, 10.1300, 19.8800, "Phone", error: 24)
    let coarse = PhotoFixFusion.coarseFixes(guesses + [airport])
    #expect(Set(coarse.map(\.id)) == Set(guesses.map(\.id)))
    #expect(coarse.allSatisfy { $0.estimate == airport.coordinate && $0.after == airport.id && $0.before == nil })
    #expect(PhotoFixFusion.setAside(guesses + [airport]) == Set(guesses.map(\.id)))
  }

  @Test func aRoughGuessWithNoPreciseReadingInsideItsErrorGetsNoProposal() throws {
    // The stated error is 1.5 km and the only precise reading is 40 km away: it is about another place.
    let guess = try fix(0, 15.0000, 30.0000, "Phone", error: 1_500)
    let elsewhere = try fix(30, 15.36, 30.00, "Phone", error: 20)
    let late = try fix(200, 15.0001, 30.0001, "Phone", error: 20)
    let coarse = PhotoFixFusion.coarseFixes([guess, elsewhere, late])
    #expect(coarse.count == 1 && coarse[0].estimate == nil)
  }

  @Test func ordinaryAndUnstatedErrorsAreNotRoughGuesses() throws {
    let fixes = [try fix(0, 10.00, 20.00, "Phone", error: 35), try fix(5, 10.001, 20.00, "Camera", error: nil), try fix(9, 10.002, 20.00, "Phone", error: 800)]
    #expect(PhotoFixFusion.coarseFixes(fixes).isEmpty && PhotoFixFusion.setAside(fixes).isEmpty)
  }

  @Test func betweenTwoPreciseReadingsTheProposalFollowsTheTime() throws {
    let before = try fix(0, 10.000, 20.000, "Phone", error: 10), after = try fix(20, 10.010, 20.000, "Phone", error: 10)
    let guess = try fix(5, 10.06, 19.95, "Phone", error: 20_000)
    let coarse = try #require(PhotoFixFusion.coarseFixes([before, guess, after]).first)
    let estimate = try #require(coarse.estimate)
    #expect(abs(estimate.latitude - 10.0025) < 0.0005 && coarse.before == before.id && coarse.after == after.id)
  }

  /// A phone in a car records a 5.6 km guess near the town it left ten minutes ago; a second later it
  /// records a precise reading 7.8 km on, outside that error. The photo is placed by the time, beside
  /// the reading a second later, not back at the town.
  @Test func aPreciseReadingOfTheSameDeviceAMomentAwayPlacesARoughGuessOutsideItsError() throws {
    let town = try fix(0, 10.0000, 20.0000, "Phone", error: 5)
    let guess = try fix(9.73, 10.0013, 19.97154, "Phone", error: 5_600)
    let onward = try fix(9.75, 10.0527, 19.92370, "Phone", error: 5)
    let coarse = try #require(PhotoFixFusion.coarseFixes([town, guess, onward]).first)
    let estimate = try #require(coarse.estimate)
    #expect(GeoMath.distance(estimate, onward.coordinate) < 100 && coarse.before == town.id && coarse.after == onward.id)
    // A second from that reading it is a place a route can pass through, not a region of kilometres.
    #expect(coarse.radiusMeters <= TripAnalyzer.maximumRouteAnchorUncertaintyMeters)
    // Another camera's reading a moment later says nothing of where this phone was.
    let other = try fix(9.75, 10.0527, 19.92370, "Camera", error: 5)
    #expect(try #require(PhotoFixFusion.coarseFixes([town, guess, other]).first).estimate == town.coordinate)
    // Nor one the reading before could not have reached: 300 km in ten minutes.
    let far = try fix(9.75, 12.64, 19.92370, "Phone", error: 5)
    #expect(try #require(PhotoFixFusion.coarseFixes([town, guess, far]).first).after == nil)
  }

  @Test func aSingleReadingADeviceCouldNotHaveReachedIsASpike() throws {
    // Three photos a minute apart from one phone; the middle one is 3 km away.
    let a = try fix(0, 10.0000, 20.0000, "Phone", error: 10), bad = try fix(1, 10.0270, 20.0000, "Phone", error: 30)
    let c = try fix(2, 10.0002, 19.9999, "Phone", error: 10)
    let spike = try #require(PhotoFixFusion.spikes([a, bad, c]).first)
    #expect(spike.id == bad.id && spike.before == a.id && spike.after == c.id)
    #expect(GeoMath.distance(spike.estimate, a.coordinate) < 30 && PhotoFixFusion.setAside([a, bad, c]) == [bad.id])
  }

  @Test func anotherPersonsCameraOrARealDriveIsNotASpike() throws {
    // The far reading belongs to a second camera: possibly a second person.
    let a = try fix(0, 10.0000, 20.0000, "Phone", error: 10), other = try fix(1, 10.0270, 20.0000, "Camera", error: nil)
    let c = try fix(2, 10.0002, 19.9999, "Phone", error: 10)
    #expect(PhotoFixFusion.spikes([a, other, c]).isEmpty)
    // One device moving steadily away at speed is travel, not a spike.
    let drive = try (0..<4).map { try fix(Double($0), 10.00 + Double($0) * 0.02, 20.00, "Phone", error: 10) }
    #expect(PhotoFixFusion.spikes(drive).isEmpty)
    // A slow there-and-back over many minutes is a walk.
    let walk = [try fix(0, 10.0000, 20.00, "Phone", error: 10), try fix(8, 10.0035, 20.00, "Phone", error: 10), try fix(16, 10.0001, 20.00, "Phone", error: 10)]
    #expect(PhotoFixFusion.spikes(walk).isEmpty)
  }

  @Test func aShortFastExcursionAsideIsASpike() throws {
    // Two readings 190 m apart, 202 s between them; the one in between is 500 m aside, reached at 12 m/s
    // and left at about 3 m/s.
    let north = 500.0 / 111_195, between = 190.0 / 111_195
    let a = try fix(0, 10.0000, 20.0000, "Phone"), bad = try fix(43.0 / 60, 10.0000 + north, 20.0000, "Phone")
    let c = try fix(202.0 / 60, 10.0000 + between, 20.0000, "Phone")
    let spike = try #require(PhotoFixFusion.spikes([a, bad, c]).first)
    #expect(spike.id == bad.id && spike.before == a.id && spike.after == c.id)
    #expect(GeoMath.distance(spike.estimate, a.coordinate) < 200 && PhotoFixFusion.explainedEstimates([a, bad, c])[bad.id]?.rule == .singleJump)
    // The original reading is kept: only an estimate is added.
    #expect(bad.coordinate.latitude == 10.0000 + north)
    // It says it was found as an excursion a car could make, not as a jump no ground travel makes.
    #expect(spike.kind == .excursion && PhotoFixFusion.explainedEstimates([a, bad, c])[bad.id]?.briefExcursion == true)
  }

  @Test func anExcursionIsToldApartFromAJumpAndNeedsANamedDevice() throws {
    let north = 500.0 / 111_195, between = 190.0 / 111_195
    // The same shape from readings without a device name: they may be several devices'.
    let a = try fix(0, 10.0000, 20.0000, ""), bad = try fix(43.0 / 60, 10.0000 + north, 20.0000, "")
    let c = try fix(202.0 / 60, 10.0000 + between, 20.0000, "")
    #expect(PhotoFixFusion.spikes([a, bad, c]).isEmpty)
    // A jump no ground travel makes is still one without a name, and says so.
    let x = try fix(0, 10.0000, 20.0000, ""), far = try fix(1, 10.0270, 20.0000, ""), z = try fix(2, 10.0002, 19.9999, "")
    let jump = try #require(PhotoFixFusion.spikes([x, far, z]).first)
    #expect(jump.id == far.id && jump.kind == .jump && PhotoFixFusion.explainedEstimates([x, far, z])[far.id]?.briefExcursion == nil)
    // The owner reads which of the two it was.
    func revision(_ excursion: Bool?) -> AutomaticPhotoPlacementRevision {
      AutomaticPhotoPlacementRevision(id: UUID(), tripID: UUID(), photoID: bad.id, recorded: bad.coordinate, placed: a.coordinate,
        rule: .singleJump, radiusMeters: 100, witnessPhotoIDs: [a.id, c.id], briefExcursion: excursion,
        method: AutomaticPhotoPlacementRevision.method, createdAt: Date(), supersedesID: nil)
    }
    #expect(revision(true).explanation.contains("몇 분 사이에 멀리 벗어났다가") && !revision(true).explanation.contains("갈 수 없는"))
    #expect(revision(nil).explanation.contains("갈 수 없는"))
    // A revision saved before the flag reads as before.
    struct Earlier: Encodable { let id: UUID, tripID: UUID, photoID: UUID, recorded: GeoCoordinate, placed: GeoCoordinate?,
      rule: PhotoFixFusion.Correction.Rule?, radiusMeters: Double?, witnessPhotoIDs: [UUID], method: String, createdAt: Date, supersedesID: UUID? }
    let old = Earlier(id: UUID(), tripID: UUID(), photoID: bad.id, recorded: bad.coordinate, placed: a.coordinate, rule: .singleJump,
      radiusMeters: 100, witnessPhotoIDs: [], method: "photo-fix-fusion-v1", createdAt: Date(), supersedesID: nil)
    let decoded = try JSONDecoder().decode(AutomaticPhotoPlacementRevision.self, from: JSONEncoder().encode(old))
    #expect(decoded.briefExcursion == nil && decoded.rule == .singleJump)
  }

  @Test func aLongerDriveOutAndBackOrAWalkIsNotAnExcursionSpike() throws {
    let degree = 111_195.0
    // A 2 km drive out and back over a quarter of an hour.
    let drive = [try fix(0, 10.0000, 20.0000, "Phone"), try fix(7.5, 10.0000 + 2_000 / degree, 20.0000, "Phone"),
                 try fix(15, 10.0000 + 50 / degree, 20.0000, "Phone")]
    #expect(PhotoFixFusion.spikes(drive).isEmpty)
    // A walk at 1.4 m/s out 400 m and back.
    let walk = [try fix(0, 10.0000, 20.0000, "Phone"), try fix(400 / 1.4 / 60, 10.0000 + 400 / degree, 20.0000, "Phone"),
                try fix(800 / 1.4 / 60, 10.0000 + 20 / degree, 20.0000, "Phone")]
    #expect(PhotoFixFusion.spikes(walk).isEmpty)
    // A ride on along a road at 12 m/s: the readings around it are far apart, nothing turns back.
    let ride = [try fix(0, 10.0000, 20.0000, "Phone"), try fix(1, 10.0000 + 720 / degree, 20.0000, "Phone"),
                try fix(2, 10.0000 + 1_440 / degree, 20.0000, "Phone")]
    #expect(PhotoFixFusion.spikes(ride).isEmpty)
  }

  @Test func theFirstReadingAfterAPauseThatKeptTheOldPlaceIsHeld() throws {
    // Twenty minutes put away; the first photo still says where the phone was, five seconds later it is 11 km on.
    let before = try fix(0, 10.0000, 20.0000, "Phone", error: nil)
    let held = try fix(20, 9.9995, 20.0003, "Phone", error: nil)
    let far = try fix(20 + 5.0 / 60, 10.1000, 20.0000, "Phone", error: nil)
    let next = try fix(21, 10.1005, 20.0005, "Phone", error: nil)
    let found = try #require(PhotoFixFusion.heldFixes([before, held, far, next]).first)
    #expect(found.id == held.id && found.before == before.id && found.after == far.id)
    #expect(GeoMath.distance(found.estimate, far.coordinate) < 100)
    #expect(PhotoFixFusion.setAside([before, held, far, next]) == [held.id])
    #expect(PhotoFixFusion.explainedEstimates([before, held, far, next])[held.id]?.rule == .singleJump)
    // The same jump with no pause before it: nothing says which reading is old.
    let soon = try fix(1, 9.9995, 20.0003, "Phone", error: nil)
    let soonFar = try fix(1 + 5.0 / 60, 10.1000, 20.0000, "Phone", error: nil), soonNext = try fix(2, 10.1005, 20.0005, "Phone", error: nil)
    #expect(PhotoFixFusion.heldFixes([before, soon, soonFar, soonNext]).isEmpty)
    // The journey goes back to the old place: the far reading is the bad one.
    let back = try fix(21, 9.9996, 20.0002, "Phone", error: nil)
    #expect(PhotoFixFusion.heldFixes([before, held, far, back]).isEmpty)
    // A pause too short for the trip: no ground travel explains it either way.
    let shortHeld = try fix(3, 9.9995, 20.0003, "Phone", error: nil)
    let shortFar = try fix(3 + 5.0 / 60, 10.1000, 20.0000, "Phone", error: nil), shortNext = try fix(4, 10.1005, 20.0005, "Phone", error: nil)
    #expect(PhotoFixFusion.heldFixes([before, shortHeld, shortFar, shortNext]).isEmpty)
    // A fast train a minute after the platform photo: real travel, not a held reading.
    let platform = try fix(20, 9.9995, 20.0003, "Phone", error: nil)
    let train = try fix(21, 10.0265, 20.0003, "Phone", error: nil), onward = try fix(22, 10.0535, 20.0003, "Phone", error: nil)
    #expect(PhotoFixFusion.heldFixes([before, platform, train, onward]).isEmpty)
    // Another person's phone of the same model: the first phone is back at its place soon after.
    let again = try fix(40, 9.9999, 20.0001, "Phone", error: nil)
    #expect(PhotoFixFusion.heldFixes([before, held, far, next, again]).isEmpty)
    // Climbing out after take-off: the far readings move on faster than anything on the ground.
    let climb = try fix(20 + 25.0 / 60, 10.1700, 20.0000, "Phone", error: nil)
    #expect(PhotoFixFusion.heldFixes([before, held, far, climb]).isEmpty)
    // A reading of no place, or photos with no device name, are not one device's journey.
    let nowhere = try fix(21, 0, 0, "Phone", error: nil)
    #expect(PhotoFixFusion.heldFixes([before, held, far, nowhere]).isEmpty)
    let unnamed = try [before, held, far, next].map { try fix(($0.time.timeIntervalSince1970 - 3_000_000) / 60, $0.coordinate.latitude, $0.coordinate.longitude, "", error: nil) }
    #expect(PhotoFixFusion.heldFixes(unnamed).isEmpty)
  }

  @Test func readingsThatWereNotRefreshedAreHeldWhereverTheyStand() throws {
    // After lunch in town the phone keeps the bus stop for three photos over two minutes; then it is 39 km on.
    let town = try fix(0, 10.0000, 20.0000, "Phone", error: nil)
    let stop = try (0..<3).map { try fix(50 + Double($0), 9.9850, 20.0100, "Phone", error: nil) }
    let far = try fix(52 + 5.0 / 60, 9.6500, 20.1400, "Phone", error: nil)
    let next = try fix(53, 9.6400, 20.1500, "Phone", error: nil)
    let found = PhotoFixFusion.heldFixes([town] + stop + [far, next])
    #expect(Set(found.map(\.id)) == Set(stop.map(\.id)) && found.allSatisfy { $0.before == town.id && $0.after == far.id })
    // On the move: one photo still carries the place of two minutes before, four seconds before a fresh one 2.6 km on.
    let moving = try (0..<4).map { try fix(Double($0) / 4, 10.0000 - Double($0) * 0.0040, 20.0000, "Phone", error: nil) }
    let lagging = try fix(2.2, 9.9875, 20.0000, "Phone", error: nil)
    let fresh = try fix(2.2 + 4.0 / 60, 9.9640, 20.0000, "Phone", error: nil), on = try fix(2.5, 9.9605, 20.0000, "Phone", error: nil)
    #expect(PhotoFixFusion.heldFixes(moving + [lagging, fresh, on]).map(\.id) == [lagging.id])
    // A fast train with fresh readings every minute is travel, however fast.
    let train = try (0..<8).map { try fix(Double($0), 10.00 - Double($0) * 0.045, 20.00, "Phone", error: nil) }
    #expect(PhotoFixFusion.heldFixes(train).isEmpty)
    // A short flight: gate and cabin photos keep the departure's place, the first photo after landing
    // is 340 km on five minutes after the last cabin one. A flight is left alone: the gate was real.
    let hotel = try fix(0, 10.00, 20.00, "Phone", error: nil)
    let gate = try [90, 95, 100, 105, 120, 140, 160].map { try fix(Double($0), 10.13, 19.88, "Phone", error: nil) }
    let landed = try fix(165, 12.85, 21.14, "Phone", error: nil), taxi = try fix(175, 12.849, 21.141, "Phone", error: nil)
    #expect(PhotoFixFusion.heldFixes([hotel] + gate + [landed, taxi]).isEmpty)
    // Two people with the same phone model apart for an afternoon: the first comes back to the museum later.
    let museum = try (0..<3).map { try fix(60 + Double($0) * 10, 9.9850, 20.0100, "Phone", error: nil) }
    let friend = try fix(95, 9.6500, 20.1400, "Phone", error: nil), friendNext = try fix(100, 9.6490, 20.1410, "Phone", error: nil)
    let back = try fix(230, 9.9849, 20.0101, "Phone", error: nil)
    #expect(PhotoFixFusion.heldFixes([town] + museum + [friend, friendNext, back]).isEmpty)
  }

  @Test func everySetAsidePhotoWithAnEstimateIsPlacedThere() throws {
    let a = try fix(0, 10.0000, 20.0000, "Phone", error: 10), spike = try fix(1, 10.0270, 20.0000, "Phone", error: 30)
    let c = try fix(2, 10.0002, 19.9999, "Phone", error: 10)
    let guess = try fix(30, 10.06, 19.95, "Phone", error: 20_000), lonely = try fix(300, 10, 10, "Phone", error: 50_000)
    let estimates = PhotoFixFusion.estimates([a, spike, c, guess, lonely])
    #expect(Set(estimates.keys) == [spike.id, guess.id])
    #expect(estimates[guess.id] == c.coordinate)
  }

  @Test func aPhotoWithoutPositionIsPlacedByTheTrustedPositionsAroundIt() throws {
    let a = try fix(0, 10.0000, 20.0000, "Phone", error: 10), b = try fix(20, 10.0100, 20.0000, "Phone", error: 10)
    let time = { (minutes: Double) in Date(timeIntervalSince1970: 3_000_000 + minutes * 60) }
    let between = UUID(), near = UUID(), lonely = UUID()
    let estimates = PhotoFixFusion.timeEstimates(unlocated: [(between, time(5)), (near, time(23)), (lonely, time(200))], trusted: [a, b])
    #expect(abs(try #require(estimates[between]).latitude - 10.0025) < 0.0005)
    #expect(estimates[near] == b.coordinate && estimates[lonely] == nil)
    // Two readings far apart in place say nothing about where the photo between them was taken.
    let far = try fix(20, 10.41, 20.44, "Phone", error: 10)
    #expect(PhotoFixFusion.timeEstimates(unlocated: [(between, time(10))], trusted: [a, far]).isEmpty)
  }

  @Test func aPhotoBetweenTwoReadingsAtTheSameSpotHoursApartIsPlacedThere() throws {
    let time = { (minutes: Double) in Date(timeIntervalSince1970: 3_000_000 + minutes * 60) }
    let museum = try fix(0, 9.9900, 20.0100, "Phone", error: 10), leaving = try fix(150, 9.9898, 20.0101, "Phone", error: 10)
    let inside = UUID()
    #expect(PhotoFixFusion.timeEstimates(unlocated: [(inside, time(70))], trusted: [museum, leaving])[inside] != nil)
    // Hours apart and in different places: nothing is known about where it was taken.
    let elsewhere = try fix(150, 10.00, 20.00, "Phone", error: 10)
    #expect(PhotoFixFusion.timeEstimates(unlocated: [(inside, time(70))], trusted: [museum, elsewhere]).isEmpty)
  }

  /// A reading with a stated error of a few km stands on the route only where both neighbours are far
  /// beyond that error; the analysis and the drawn line share this rule.
  @Test func aRoughReadingBetweenFarNeighboursStandsOnTheRouteAndOneBetweenNearOnesDoesNot() throws {
    func fix(_ minutes: Double, _ longitude: Double, _ error: Double) throws -> PhotoFixFusion.Fix {
      .init(id: UUID(), time: Date(timeIntervalSince1970: 3_000_000 + minutes * 60),
        coordinate: try GeoCoordinate(latitude: 10.0, longitude: longitude), camera: "Phone", accuracyMeters: error)
    }
    let far = [try fix(0, 20.0, 5), try fix(70, 21.02, 1_500), try fix(250, 22.75, 5)]
    #expect(PhotoFixFusion.standingRough(far) == [far[1].id])
    #expect(PhotoFixFusion.standingRough(far, corrected: [far[1].id]).isEmpty)
    let near = [try fix(0, 20.000, 5), try fix(1, 20.004, 1_500), try fix(2, 20.008, 5)]
    #expect(PhotoFixFusion.standingRough(near).isEmpty)
    let region = [try fix(0, 20.0, 5), try fix(70, 21.02, 9_000), try fix(250, 22.75, 5)]
    #expect(PhotoFixFusion.standingRough(region).isEmpty)
    // The photos' evidence keeps the standing reading on the route, so the moves pass through it.
    #expect(PhotoFixFusion.setAside(far) == [far[1].id])
  }

  /// Every rule read once for all the questions (`PhotoFixFusion.Reading`), the jumps, flights and rough
  /// guesses side by side, answers each question as asking the rules again for each one does.
  @Test func readingEveryRuleOnceAnswersAsAskingEachRuleAgain() throws {
    var fixes: [PhotoFixFusion.Fix] = []
    func add(_ minutes: Double, _ latitude: Double, _ longitude: Double, _ camera: String, error: Double? = 10) throws {
      fixes.append(.init(id: UUID(), time: Date(timeIntervalSince1970: 3_000_000 + minutes * 60),
        coordinate: try GeoCoordinate(latitude: latitude, longitude: longitude), camera: camera, accuracyMeters: error))
    }
    // A phone walking north, with single jumps, rough guesses and a flight far south part way.
    for step in 0..<160 {
      let minutes = Double(step) * 2, latitude = 10.00 + Double(step) * 0.0009
      if step % 23 == 11 { try add(minutes, latitude + 0.05, 20.00, "Phone") }
      else if step % 17 == 5 { try add(minutes, latitude + 0.004, 20.00, "Phone", error: 3_000) }
      else { try add(minutes, latitude, 20.00, "Phone") }
    }
    for step in 0..<40 { try add(330 + Double(step) * 3, 15.0 + Double(step) * 0.0005, 30.0, "Phone") }
    try add(323, -20.0, 170.0, "Phone")
    // A linked camera repeating the phone's first place for an hour, and a friend's phone far away.
    for step in 0..<20 { try add(10 + Double(step) * 3, 10.00, 20.00, "Camera") }
    for step in 0..<6 { try add(41 + Double(step) * 20, 30.0, 60.0, "Friend") }
    let serial = PhotoFixFusion.Reading(fixes, width: 1), parallel = PhotoFixFusion.Reading(fixes, width: 4)
    #expect(!serial.setAside.isEmpty && !serial.explainedEstimates.isEmpty)
    #expect(parallel.asides.all == serial.asides.all && parallel.asides.roughOnly == serial.asides.roughOnly)
    #expect(parallel.explainedEstimates == serial.explainedEstimates)
    let corrected = Set(serial.explainedEstimates.keys)
    #expect(parallel.standingRough(corrected: corrected) == serial.standingRough(corrected: corrected))
    let trusted: Set<UUID> = [fixes[11].id], confirmed: Set<UUID> = [fixes[5].id]
    #expect(parallel.elsewhere(trusted: trusted, confirmed: confirmed) == serial.elsewhere(trusted: trusted, confirmed: confirmed))
    #expect(parallel.elsewhere(trusted: [], confirmed: []) == serial.elsewhere(trusted: [], confirmed: []))
    // The plain questions, whichever way they are read, give the same answers.
    #expect(PhotoFixFusion.setAside(fixes) == serial.setAside && PhotoFixFusion.explainedEstimates(fixes) == serial.explainedEstimates)
    #expect(PhotoFixFusion.standingRough(fixes, corrected: corrected) == serial.standingRough(corrected: corrected))
  }

  /// Many cameras' readings, more than one stretch of them, read with every camera and every stretch
  /// side by side, give what one worker reading them in turn gives: the same jumps, late readings, rough
  /// guesses, flight outliers and corrections, and the rough guesses in the order of one pass.
  @Test func readingCamerasAndStretchesSideBySideAnswersAsOneWorker() throws {
    var fixes: [PhotoFixFusion.Fix] = []
    func add(_ minutes: Double, _ latitude: Double, _ longitude: Double, _ camera: String, error: Double? = 10) throws {
      fixes.append(.init(id: UUID(), time: Date(timeIntervalSince1970: 3_000_000 + minutes * 60),
        coordinate: try GeoCoordinate(latitude: latitude, longitude: longitude), camera: camera, accuracyMeters: error))
    }
    for (offset, camera) in ["Phone", "Tablet", "", "Watch", "Camera"].enumerated() {
      for step in 0..<700 {
        let minutes = Double(step) * 2 + Double(offset) * 0.3, latitude = 10.00 + Double(step) * 0.0009 + Double(offset) * 0.0001
        if step % 23 == 11 { try add(minutes, latitude + 0.05, 20.00, camera) }
        else if step % 17 == 5 { try add(minutes, latitude + 0.004, 20.00, camera, error: 3_000) }
        else if step % 97 == 40 { try add(minutes, latitude - 0.0009 * 6, 20.00, camera) } // a late reading after a pause
        else { try add(minutes, latitude, 20.00, camera) }
      }
    }
    for step in 0..<20 { try add(10 + Double(step) * 3, 10.00, 20.00, "Linked") }
    // Two cameras, each put away for twenty minutes, whose first photo after keeps the old place.
    for (offset, camera) in ["Watch", "Tablet"].enumerated() {
      let start = 2_000 + Double(offset) * 100, east = 20.00 + Double(offset) * 0.1
      try add(start, 10.0000, east, camera)
      try add(start + 20, 9.9995, east + 0.0003, camera)
      try add(start + 20 + 5.0 / 60, 10.1000, east, camera)
      try add(start + 21, 10.1005, east + 0.0005, camera)
    }
    #expect(fixes.count > 2_048)
    let serial = PhotoFixFusion.Reading(fixes, width: 1)
    #expect(!serial.setAside.isEmpty && !serial.explainedEstimates.isEmpty)
    for width in [2, 4, 8] {
      let parallel = PhotoFixFusion.Reading(fixes, width: width)
      #expect(parallel.asides.all == serial.asides.all && parallel.asides.roughOnly == serial.asides.roughOnly)
      #expect(parallel.explainedEstimates == serial.explainedEstimates)
      #expect(parallel.elsewhere(trusted: [], confirmed: []) == serial.elsewhere(trusted: [], confirmed: []))
    }
    // Each camera read alone gives that camera's part of every camera read in turn.
    let frozen = Set(PhotoFixFusion.staleFixes(fixes).map(\.id))
    let groups = PhotoFixFusion.jumpGroups(fixes, frozen: frozen)
    #expect(groups.count == 6)
    let spikes = PhotoFixFusion.spikes(fixes, frozen: frozen)
    let perCamera = groups.map { PhotoFixFusion.spikes(ofOneCamera: $0) }
    #expect(!spikes.isEmpty && Set(perCamera.joined().map(\.id)) == Set(spikes.map(\.id)) && perCamera.joined().count == spikes.count)
    let held = PhotoFixFusion.heldFixes(fixes, frozen: frozen, jumps: Set(spikes.map(\.id)))
    let heldPerCamera = zip(groups, perCamera).flatMap { PhotoFixFusion.heldFixes(ofOneCamera: $0, jumps: Set($1.map(\.id))) }
    #expect(Set(held.map(\.id)).count == 2 && Set(held.map(\.id)).isDisjoint(with: spikes.map(\.id)))
    #expect(Dictionary(uniqueKeysWithValues: heldPerCamera.map { ($0.id, $0) }) == Dictionary(uniqueKeysWithValues: held.map { ($0.id, $0) }))
    // Stretches of the readings, however they are cut, join to one pass's rough guesses in its order.
    let (sorted, precise) = PhotoFixFusion.coarseReadings(fixes, frozen: frozen)
    let whole = PhotoFixFusion.coarseFixes(fixes, frozen: frozen)
    #expect(!whole.isEmpty)
    for size in [1, 7, 512, 1_000] {
      let joined = stride(from: 0, to: sorted.count, by: size).flatMap {
        PhotoFixFusion.coarseFixes(sorted[$0..<min($0 + size, sorted.count)], precise: precise)
      }
      #expect(joined == whole)
    }
  }
}
