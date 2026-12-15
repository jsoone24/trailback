import Foundation
import Testing
@testable import JourneyCore

struct RecallRailLineTests {
  /// The counts a progress closure heard, in order.
  final class Steps: @unchecked Sendable {
    private let lock = NSLock()
    private var heard: [(done: Int, total: Int)] = []
    func add(_ done: Int, _ total: Int) { lock.lock(); heard.append((done, total)); lock.unlock() }
    var all: [(done: Int, total: Int)] { lock.lock(); defer { lock.unlock() }; return heard }
  }
  /// A 3.3 km hop in six minutes between two points that lie by a railway.
  private func trip(_ fixture: ArchiveFixture, railLatitude: Double) async throws -> (LibrarySession, UUID) {
    let library = try LibrarySession.create(at: fixture.library, title: "Rail line inference")
    let gpx = fixture.root.appendingPathComponent("hop.gpx")
    try Data("<gpx><trk><trkseg><trkpt lat='0' lon='0'><time>2026-06-14T00:00:00Z</time></trkpt><trkpt lat='0' lon='0.03'><time>2026-06-14T00:06:00Z</time></trkpt></trkseg></trk></gpx>".utf8).write(to: gpx)
    let source = try await library.importEvidence(at: gpx)
    let saved = try await library.saveTrip(title: "Rail", start: TripTests.start, end: TripTests.start.addingTimeInterval(3600),
      timeZoneID: "UTC", photoIDs: [], evidenceSourceIDs: [source.id])
    _ = try await library.analyzeTrip(tripID: saved.trip.id)
    let nodes = (0...8).map { "<node id='\($0 + 1)' lat='\(railLatitude)' lon='\(-0.002 + Double($0) * 0.0042)'/>" }.joined()
    let refs = (0...8).map { "<nd ref='\($0 + 1)'/>" }.joined()
    let osm = fixture.root.appendingPathComponent("rail.osm")
    try Data("<osm>\(nodes)<way id='10'>\(refs)<tag k='railway' v='rail'/></way></osm>".utf8).write(to: osm)
    _ = try await library.importNetwork(at: osm, origin: .synthetic, includeTransportWays: true)
    return (library, saved.trip.id)
  }

  @Test func aHopBetweenTwoPointsByARailwayIsDrawnAlongIt() async throws {
    let fixture = try ArchiveFixture(); defer { fixture.clean() }
    let (library, tripID) = try await trip(fixture, railLatitude: 0.001)
    let heard = Steps()
    let lines = try await library.inferRecallRailLines(tripID: tripID, progress: { heard.add($0, $1) })
    let line = try #require(lines.first)
    // The one hop that could be a train ride is checked, and the count says so.
    #expect(heard.all.map { "\($0.done)/\($0.total)" } == ["0/1", "1/1"])
    #expect(lines.count == 1 && line.basis == .nearRailway && line.geometry.count >= 2)
    #expect(line.geometry.allSatisfy { abs($0.latitude - 0.001) < 0.0001 })
    // Kept, and replaced rather than duplicated when inferred again.
    _ = try await library.inferRecallRailLines(tripID: tripID)
    #expect(try await library.recallRailLines(tripID: tripID).count == 1)
  }

  @Test func lookingAgainForOtherPhotosLeavesARideTheyWereNotTakenAtAsItIs() async throws {
    let fixture = try ArchiveFixture(); defer { fixture.clean() }
    let (library, tripID) = try await trip(fixture, railLatitude: 0.001)
    let line = try #require(try await library.inferRecallRailLines(tripID: tripID).first)
    // A photo the trip does not hold was read: no hop is looked at, and the ride found before stays.
    let heard = Steps()
    #expect(try await library.inferRecallRailLines(tripID: tripID, touching: [UUID()], progress: { heard.add($0, $1) }).isEmpty)
    #expect(heard.all.allSatisfy { $0.total == 0 })
    #expect(try await library.recallRailLines(tripID: tripID).map(\.id) == [line.id])
  }

  @Test func lookingAgainAtTheHopsWhoseModeWasSavedTouchesOnlyThose() async throws {
    let fixture = try ArchiveFixture(); defer { fixture.clean() }
    let (library, tripID) = try await trip(fixture, railLatitude: 0.001)
    let line = try #require(try await library.inferRecallRailLines(tripID: tripID).first)
    // Another hop's save: this ride is not looked at and stays as it is.
    let heard = Steps()
    #expect(try await library.inferRecallRailLines(tripID: tripID, moves: [UUID()], progress: { heard.add($0, $1) }).isEmpty)
    #expect(heard.all.allSatisfy { $0.total == 0 })
    #expect(try await library.recallRailLines(tripID: tripID).map(\.id) == [line.id])
    // The owner saves the ride's hop as a walk: looking at that hop alone takes its ride away.
    let analysis = try #require(try await library.tripWorkspace(tripID: tripID).analysis)
    _ = try await library.reviewTripCandidate(tripID: tripID, analysisID: analysis.id, candidateID: line.movementID,
      decision: .accepted, title: "도보", mode: .walking, reason: "test")
    #expect(try await library.inferRecallRailLines(tripID: tripID, moves: [line.movementID]).isEmpty)
    #expect(try await library.recallRailLines(tripID: tripID).isEmpty)
    // Saved as a train again: the same hop alone gets its ride back.
    _ = try await library.reviewTripCandidate(tripID: tripID, analysisID: analysis.id, candidateID: line.movementID,
      decision: .accepted, title: "기차", mode: .rail, reason: "test")
    let ride = try await library.inferRecallRailLines(tripID: tripID, moves: [line.movementID])
    #expect(ride.count == 1 && ride.first?.basis == .owner)
    #expect(try await library.recallRailLines(tripID: tripID).count == 1)
  }

  @Test func onlyScenesReadAfterAMomentAreTheNewOnes() async throws {
    let fixture = try ArchiveFixture(); defer { fixture.clean() }
    let library = try LibrarySession.create(at: fixture.library, title: "New scenes")
    let (a, b, c) = (UUID(), UUID(), UUID())
    try await library.recordPhotoScene(photoID: a, setting: "street", model: "test")
    let moment = Date()
    try await Task.sleep(for: .milliseconds(20))
    try await library.recordPhotoScene(photoID: b, setting: "train_or_station", model: "test")
    try await library.recordPhotoScene(photoID: c, setting: "vehicle", model: "test")
    // A photo outside the ones asked about, and one read before the moment, are left out.
    #expect(try await library.photosWithScenesRead(after: moment, among: [a, b]) == [b])
    // Read again after the moment: it is new again.
    try await library.recordPhotoScene(photoID: a, setting: "indoor", model: "test")
    #expect(try await library.photosWithScenesRead(after: moment, among: [a, b, c]) == [a, b, c])
    #expect(try await library.photosWithScenesRead(after: Date(), among: [a, b, c]).isEmpty)
  }

  @Test func aRailwayFarFromThePhotosIsNotATrain() async throws {
    let fixture = try ArchiveFixture(); defer { fixture.clean() }
    let (far, farTrip) = try await trip(fixture, railLatitude: 0.008)
    #expect(try await far.inferRecallRailLines(tripID: farTrip).isEmpty)
  }

  @Test func aRideAcrossTwoAreasIsDrawnAlongTheRailwayInBoth() async throws {
    let fixture = try ArchiveFixture(); defer { fixture.clean() }
    let library = try LibrarySession.create(at: fixture.library, title: "Rail across areas")
    let gpx = fixture.root.appendingPathComponent("hop.gpx")
    try Data("<gpx><trk><trkseg><trkpt lat='0' lon='0'><time>2026-06-14T00:00:00Z</time></trkpt><trkpt lat='0' lon='0.03'><time>2026-06-14T00:06:00Z</time></trkpt></trkseg></trk></gpx>".utf8).write(to: gpx)
    let source = try await library.importEvidence(at: gpx)
    let saved = try await library.saveTrip(title: "Rail", start: TripTests.start, end: TripTests.start.addingTimeInterval(3600),
      timeZoneID: "UTC", photoIDs: [], evidenceSourceIDs: [source.id])
    _ = try await library.analyzeTrip(tripID: saved.trip.id)
    // Two areas meet at node 5: neither holds both ends of the ride, together they hold the railway.
    func area(_ name: String, _ way: Int, _ ids: ClosedRange<Int>) async throws {
      let nodes = ids.map { "<node id='\($0)' lat='0.001' lon='\(-0.002 + Double($0 - 1) * 0.0042)'/>" }.joined()
      let refs = ids.map { "<nd ref='\($0)'/>" }.joined()
      let osm = fixture.root.appendingPathComponent(name)
      try Data("<osm>\(nodes)<way id='\(way)'>\(refs)<tag k='railway' v='rail'/></way></osm>".utf8).write(to: osm)
      _ = try await library.importNetwork(at: osm, origin: .synthetic, includeTransportWays: true)
    }
    try await area("west.osm", 10, 1...5)
    try await area("east.osm", 11, 5...9)
    let line = try #require(try await library.inferRecallRailLines(tripID: saved.trip.id).first)
    #expect(line.basis == .nearRailway && line.geometry.allSatisfy { abs($0.latitude - 0.001) < 0.0001 })
    #expect((line.geometry.map(\.longitude).min() ?? 1) < 0.002 && (line.geometry.map(\.longitude).max() ?? 0) > 0.025)
  }

  /// Whether a save started from inside a train check finished before the check returned.
  final class Order: @unchecked Sendable {
    private let lock = NSLock()
    private var events: [String] = []
    func note(_ event: String) { lock.lock(); events.append(event); lock.unlock() }
    var all: [String] { lock.lock(); defer { lock.unlock() }; return events }
  }

  @Test func aModeSavedWhileTrainsAreCheckedLandsBetweenAreasAndKeepsItsHopsLine() async throws {
    let fixture = try ArchiveFixture(); defer { fixture.clean() }
    let library = try LibrarySession.create(at: fixture.library, title: "Rail in two areas")
    // Two rides by two railways far apart, each in an area of its own, with a stay between them.
    let gpx = fixture.root.appendingPathComponent("hops.gpx")
    let points = [(0.0, 0.0, "00:00"), (0.0, 0.03, "00:06"), (0.0, 0.0301, "00:30"),
                  (0.5, 0.0, "01:30"), (0.5, 0.03, "01:36"), (0.5, 0.0301, "02:00")]
      .map { "<trkpt lat='\($0.0)' lon='\($0.1)'><time>2026-06-14T\($0.2):00Z</time></trkpt>" }.joined()
    try Data("<gpx><trk><trkseg>\(points)</trkseg></trk></gpx>".utf8).write(to: gpx)
    let source = try await library.importEvidence(at: gpx)
    let saved = try await library.saveTrip(title: "Rail", start: TripTests.start, end: TripTests.start.addingTimeInterval(3 * 3600),
      timeZoneID: "UTC", photoIDs: [], evidenceSourceIDs: [source.id])
    let tripID = saved.trip.id
    let analysis = try await library.analyzeTrip(tripID: tripID)
    for (name, latitude) in [("south.osm", 0.001), ("north.osm", 0.501)] {
      let nodes = (0...8).map { "<node id='\($0 + 1)' lat='\(latitude)' lon='\(-0.002 + Double($0) * 0.0042)'/>" }.joined()
      let refs = (0...8).map { "<nd ref='\($0 + 1)'/>" }.joined()
      let osm = fixture.root.appendingPathComponent(name)
      try Data("<osm>\(nodes)<way id='10'>\(refs)<tag k='railway' v='rail'/></way></osm>".utf8).write(to: osm)
      _ = try await library.importNetwork(at: osm, origin: .synthetic, includeTransportWays: true)
    }
    let before = try await library.inferRecallRailLines(tripID: tripID)
    try #require(before.count == 2)
    let north = try #require(before.first { $0.geometry.allSatisfy { abs($0.latitude - 0.501) < 0.0001 } })
    // The owner saves the northern ride's hop as a walk while the whole trip is checked again: the save
    // is let in between the two areas, and that hop keeps the line it had for the save's own follow-up.
    let order = Order()
    let again = try await library.inferRecallRailLines(tripID: tripID, progress: { done, _ in
      guard done == 0, order.all.isEmpty else { return }
      order.note("asked")
      let started = DispatchSemaphore(value: 0)
      Task {
        started.signal()
        _ = try await library.reviewTripCandidate(tripID: tripID, analysisID: analysis.id, candidateID: north.movementID,
          decision: .accepted, title: "도보", mode: .walking, reason: "test")
        order.note("saved")
      }
      // The save has started and queues on the library while the check goes on.
      started.wait()
      Thread.sleep(forTimeInterval: 0.1)
    })
    order.note("checked")
    #expect(order.all == ["asked", "saved", "checked"])
    #expect(again.count == 1 && again.first?.movementID != north.movementID)
    let stored = try await library.recallRailLines(tripID: tripID)
    #expect(stored.count == 2 && stored.contains { $0.id == north.id })
    // The save's follow-up looks at that hop alone and takes its ride away.
    #expect(try await library.inferRecallRailLines(tripID: tripID, moves: [north.movementID]).isEmpty)
    #expect(try await library.recallRailLines(tripID: tripID).map(\.movementID) == again.map(\.movementID))
  }

  @Test func aRideStaysDrawnWhenTheTripIsAnalysedAgainWithTheMoveUnchanged() async throws {
    let fixture = try ArchiveFixture(); defer { fixture.clean() }
    let (library, tripID) = try await trip(fixture, railLatitude: 0.001)
    let line = try #require(try await library.inferRecallRailLines(tripID: tripID).first)
    // A later stop is added to the trip: the ride's move keeps its start and end.
    let later = fixture.root.appendingPathComponent("later.gpx")
    try Data("<gpx><trk><trkseg><trkpt lat='0' lon='0.0301'><time>2026-06-14T00:30:00Z</time></trkpt></trkseg></trk></gpx>".utf8).write(to: later)
    let extra = try await library.importEvidence(at: later)
    let revision = try #require(try await library.currentTrip(id: tripID))
    _ = try await library.saveTrip(id: tripID, title: revision.trip.title, start: revision.trip.start, end: revision.trip.end,
      timeZoneID: revision.trip.timeZoneID, photoIDs: revision.trip.photoIDs, evidenceSourceIDs: revision.trip.evidenceSourceIDs + [extra.id])
    let analysis = try await library.analyzeTrip(tripID: tripID)
    #expect(analysis.id != line.analysisID)
    let carried = try await library.recallRailLines(tripID: tripID).filter { $0.analysisID == analysis.id }
    #expect(carried.count == 1)
    #expect(carried.first.map { kept in kept.start == line.start && kept.end == line.end && kept.geometry == line.geometry } == true)
    #expect(carried.first.map { kept in analysis.movements.contains { $0.id == kept.movementID } } == true)
  }
}
