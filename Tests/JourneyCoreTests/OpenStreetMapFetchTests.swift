import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif
import Testing

@testable import JourneyCore

/// Fetching OpenStreetMap areas against a stand-in transport: no test reaches a server.
struct OpenStreetMapFetchTests {
  /// Records every request and answers from a script keyed by host and path.
  final class Server: @unchecked Sendable {
    private let lock = NSLock()
    private var log: [String] = [], sleeps: [Double] = []
    private let answer: @Sendable (_ host: String, _ path: String, _ call: Int) throws -> (Int, String)
    init(_ answer: @escaping @Sendable (_ host: String, _ path: String, _ call: Int) throws -> (Int, String)) { self.answer = answer }
    var requests: [String] { lock.withLock { log } }
    var waits: [Double] { lock.withLock { sleeps } }
    var transport: OpenStreetMapAreas.Transport {
      { request in
        let host = request.url?.host ?? "", path = request.url?.path ?? ""
        let call = self.lock.withLock { self.log.append(host + path); return self.log.count }
        let (status, body) = try self.answer(host, path, call)
        return (Data(body.utf8), HTTPURLResponse(url: request.url!, statusCode: status, httpVersion: "HTTP/1.1", headerFields: nil)!)
      }
    }
    var sleep: OpenStreetMapAreas.Sleep { { seconds in self.lock.withLock { self.sleeps.append(seconds) } } }
  }

  static let osm = "<?xml version='1.0'?><osm version='0.6'><way id='1'/></osm>"
  static let area = OpenStreetMapAreas.Area(box: .init(south: 1, west: 2, north: 1.1, east: 2.1), allStreets: false)

  private func ferry(_ south: Double, _ west: Double, size: Double = 0.1) -> OpenStreetMapAreas.Area {
    var area = OpenStreetMapAreas.Area(box: .init(south: south, west: west, north: south + size, east: west + size), allStreets: false)
    area.ferries = true
    return area
  }

  @Test func nearbyFerryAreasShareOneQueryAndFarOnesDoNot() throws {
    let streets = OpenStreetMapAreas.Area(box: .init(south: 0, west: 0, north: 0.05, east: 0.05), allStreets: true)
    let near = [ferry(10, 20), ferry(11, 21), ferry(11.5, 21.7, size: 0.2)], far = ferry(10, 25)
    let asked = OpenStreetMapAreas.ferryBatches([streets, near[1], far, near[0], near[2]])
    // Other areas pass through; three ferry areas within two degrees form one batch, the far one its own.
    #expect(asked.count == 3 && asked[0] == streets)
    let batch = try #require(asked.first { $0.parts.count == 3 })
    #expect(batch.ferries && Set(batch.parts) == Set(near.map(\.box)))
    #expect(batch.box == near.dropFirst().reduce(near[0].box) { $0.union($1.box) })
    #expect(batch.members.map(\.box).sorted { $0.west < $1.west } == near.map(\.box) && batch.members.allSatisfy { $0.ferries && $0.parts.isEmpty })
    let single = try #require(asked.first { $0.ferries && $0.parts.isEmpty })
    #expect(single.box == far.box && single.members == [single])
    // Batches never spread beyond the limit either way.
    let row = (0..<10).map { ferry(0, Double($0) * 0.7) }
    let batches = OpenStreetMapAreas.ferryBatches(row)
    #expect(batches.count == 4 && batches.allSatisfy { $0.box.width <= 2 && $0.box.height <= 2 })
    #expect(batches.flatMap(\.members).count == row.count)
  }

  @Test func aBatchQueryAsksForFerriesInEachMemberBoxOnly() throws {
    let near = [ferry(10, 20), ferry(11, 21)]
    let batch = try #require(OpenStreetMapAreas.ferryBatches(near).first)
    let query = OpenStreetMapAreas.query(batch)
    for member in near { #expect(query.contains("way[\"route\"=\"ferry\"](\(member.box.overpass));")) }
    #expect(!query.contains(batch.box.overpass) && !query.contains("highway") && !query.contains("railway"))
    let one = OpenStreetMapAreas.query(near[0])
    #expect(one.contains("(way[\"route\"=\"ferry\"](\(near[0].box.overpass)););") && one.contains("[timeout:90]"))
  }

  @Test func anAreaAskedForInQuartersAnswersForTheWholeOfIt() throws {
    // An area too large for one query was fetched as its four quarters; a later run must not ask for it again.
    let whole = OpenStreetMapAreas.Box(south: 30.7, west: -40.2, north: 31.4, east: -39.4)
    let quarters = try #require(OpenStreetMapAreas.quarters(whole))
    let answered = OpenStreetMapAreas.withSplitAreas(quarters.map { (box: $0, allStreets: false) })
    let southWest = try GeoCoordinate(latitude: 30.8, longitude: -40.1), northEast = try GeoCoordinate(latitude: 31.3, longitude: -39.5)
    #expect(OpenStreetMapAreas.answered(answered, from: southWest, to: northEast, allStreets: false))
    // A hop across the quarters gets no area: nothing is asked for again.
    let hop = OpenStreetMapAreas.Hop(from: try GeoCoordinate(latitude: 30.9, longitude: -40.0), to: try GeoCoordinate(latitude: 31.25, longitude: -39.6), seconds: 3_600)
    #expect(OpenStreetMapAreas.areas(for: [hop]) { from, to, allStreets in
      OpenStreetMapAreas.answered(answered, from: from, to: to, allStreets: allStreets)
    }.filter { !$0.allStreets }.isEmpty)
    // A quarter missing, or a gap between two areas, still leaves ground to ask for.
    let three = OpenStreetMapAreas.withSplitAreas(quarters.dropLast().map { (box: $0, allStreets: false) })
    #expect(!OpenStreetMapAreas.answered(three, from: southWest, to: northEast, allStreets: false))
    // Two areas fetched apart, even side by side, are not one: a hop between them is still asked for as one area.
    let apart = [OpenStreetMapAreas.Box(south: 0, west: 0, north: 1, east: 1), OpenStreetMapAreas.Box(south: 0, west: 1, north: 1, east: 2.5)]
    #expect(!OpenStreetMapAreas.answered(OpenStreetMapAreas.withSplitAreas(apart.map { (box: $0, allStreets: false) }),
      from: try GeoCoordinate(latitude: 0.5, longitude: 0.5), to: try GeoCoordinate(latitude: 0.5, longitude: 1.5), allStreets: false))
    // A quarter split again counts once its own four quarters are in.
    let deeper = try #require(OpenStreetMapAreas.quarters(quarters[0]))
    let nested = OpenStreetMapAreas.withSplitAreas((deeper + quarters.dropFirst()).map { (box: $0, allStreets: false) })
    #expect(OpenStreetMapAreas.answered(nested, from: southWest, to: northEast, allStreets: false))
    // Main roads never answer for every street.
    let near = try GeoCoordinate(latitude: 30.81, longitude: -40.11)
    #expect(!OpenStreetMapAreas.answered(answered, from: southWest, to: near, allStreets: true))
  }

  @Test func theStatusPageSaysWhenASlotIsFree() async {
    let free = "Connected as: 123\nCurrent time: 2026-11-23T00:04:35Z\nRate limit: 2\n2 slots available now.\nCurrently running queries (pid, space limit, time limit, start time):\n"
    let waiting = "Connected as: 123\nCurrent time: 2026-11-23T00:04:35Z\nRate limit: 2\nSlot available after: 2026-11-23T00:06:10Z, in 95 seconds.\nSlot available after: 2026-11-23T00:05:00Z, in 25 seconds.\nCurrently running queries (pid, space limit, time limit, start time):\n"
    #expect(OpenStreetMapAreas.secondsUntilSlot(free) == 0)
    #expect(OpenStreetMapAreas.secondsUntilSlot(waiting) == 25)
    #expect(OpenStreetMapAreas.secondsUntilSlot("Rate limit: 0\n") == 0)
    #expect(OpenStreetMapAreas.secondsUntilSlot("<html>502 Bad Gateway</html>") == nil)
    #expect(OpenStreetMapAreas.secondsUntilSlot("Rate limit: 2\n0 slots available now.\n") == nil)
    // The wait is kept between 5 seconds and 2 minutes; an unreadable page gives none.
    func wait(_ status: Int, _ body: String) async -> Double? {
      await OpenStreetMapAreas.slotWait(OpenStreetMapAreas.hosts[0], transport: Server { _, _, _ in (status, body) }.transport)
    }
    #expect(await wait(200, free) == 5)
    #expect(await wait(200, waiting) == 25)
    #expect(await wait(200, "Slot available after: 2026-11-23T00:15:00Z, in 625 seconds.") == 120)
    #expect(await wait(502, waiting) == nil)
  }

  @Test func aGatewayErrorMovesToTheNextServerAtOnce() async throws {
    let server = Server { host, _, _ in host == "overpass-api.de" ? (502, "<html>Bad Gateway</html>") : (200, Self.osm) }
    let data = try await OpenStreetMapAreas.fetch(Self.area, transport: server.transport, sleep: server.sleep)
    #expect(String(decoding: data, as: UTF8.self) == Self.osm)
    #expect(server.requests == ["overpass-api.de/api/interpreter", "z.overpass-api.de/api/interpreter"])
    #expect(server.waits.isEmpty)
  }

  @Test func whenEveryServerIsBusyItWaitsAtLeastHalfAMinute() async throws {
    let server = Server { host, path, call in
      if path == "/api/status" { return (200, "Rate limit: 2\nSlot available after: 2026-11-23T00:05:00Z, in 45 seconds.\n") }
      return call <= 3 ? (504, "") : (200, Self.osm)
    }
    _ = try await OpenStreetMapAreas.fetch(Self.area, transport: server.transport, sleep: server.sleep)
    #expect(server.requests == ["overpass-api.de/api/interpreter", "z.overpass-api.de/api/interpreter", "lz4.overpass-api.de/api/interpreter",
                                "overpass-api.de/api/status", "overpass-api.de/api/interpreter"])
    #expect(server.waits == [45])
    // A status page that announces a free slot does not shorten the wait after every server failed.
    let free = Server { _, path, call in path == "/api/status" ? (200, "2 slots available now.") : (call <= 3 ? (502, "") : (200, Self.osm)) }
    _ = try await OpenStreetMapAreas.fetch(Self.area, transport: free.transport, sleep: free.sleep)
    #expect(free.waits == [30])
  }

  @Test func aRateLimitedServerIsWaitedOutAndAskedAgain() async throws {
    let server = Server { host, path, call in
      if path == "/api/status" { return (200, "Rate limit: 2\nSlot available after: 2026-11-23T00:05:00Z, in 12 seconds.\n") }
      if host == "overpass-api.de" { return (502, "") }
      return call == 2 ? (429, "") : (200, Self.osm)
    }
    _ = try await OpenStreetMapAreas.fetch(Self.area, transport: server.transport, sleep: server.sleep)
    // The limit is per server: the next one is not asked in its place, the same one is asked once its slot is free.
    #expect(server.requests == ["overpass-api.de/api/interpreter", "z.overpass-api.de/api/interpreter",
                                "z.overpass-api.de/api/status", "z.overpass-api.de/api/interpreter"])
    #expect(server.waits == [12])
    // A rate_limited remark counts the same; without a readable status page the old steps apply.
    let remark = Server { _, path, call in
      path == "/api/status" ? (500, "") : (call == 1 ? (200, "<osm><remark>runtime error: rate_limited</remark></osm>") : (200, Self.osm))
    }
    _ = try await OpenStreetMapAreas.fetch(Self.area, transport: remark.transport, sleep: remark.sleep)
    #expect(remark.waits == [30] && remark.requests.last == "overpass-api.de/api/interpreter")
  }

  @Test func noServerReachableStopsAtOnceAndBusyServersAreLeftAfterAFewRounds() async throws {
    let none = Server { _, _, _ in throw URLError(.cannotConnectToHost) }
    await #expect(throws: URLError.self) { try await OpenStreetMapAreas.fetch(Self.area, transport: none.transport, sleep: none.sleep) }
    #expect(none.requests.count == OpenStreetMapAreas.hosts.count && none.waits.isEmpty)
    let offline = Server { _, _, _ in throw URLError(.notConnectedToInternet) }
    await #expect(throws: URLError.self) { try await OpenStreetMapAreas.fetch(Self.area, transport: offline.transport, sleep: offline.sleep) }
    #expect(offline.requests.count == 1)
    // A server that cannot be connected to is passed over like a gateway error.
    let one = Server { host, _, _ in
      if host == "overpass-api.de" { throw URLError(.cannotConnectToHost) }
      return (200, Self.osm)
    }
    _ = try await OpenStreetMapAreas.fetch(Self.area, transport: one.transport, sleep: one.sleep)
    #expect(one.requests == ["overpass-api.de/api/interpreter", "z.overpass-api.de/api/interpreter"])
    let busy = Server { _, path, _ in path == "/api/status" ? (502, "") : (503, "") }
    await #expect(throws: LibraryError.self) { try await OpenStreetMapAreas.fetch(Self.area, transport: busy.transport, sleep: busy.sleep) }
    #expect(busy.waits == [30, 60, 90])
    #expect(busy.requests.filter { $0.hasSuffix("interpreter") }.count == OpenStreetMapAreas.rounds * OpenStreetMapAreas.hosts.count)    // Servers that drop the connection mid-answer are overloaded: waited out, never asked back to back.
    let dropping = Server { _, path, _ in if path == "/api/status" { return (502, "") }; throw URLError(.networkConnectionLost) }
    await #expect(throws: LibraryError.self) { try await OpenStreetMapAreas.fetch(Self.area, transport: dropping.transport, sleep: dropping.sleep) }
    #expect(dropping.waits == [30, 60, 90])
  }
}
