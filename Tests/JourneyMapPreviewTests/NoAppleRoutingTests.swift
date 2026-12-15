import Foundation
import Testing
@testable import Journey
@testable import JourneyCore

/// Routes are never asked of Apple: a trip once approved for Apple draws as one that never was, and no
/// source file can build an Apple directions request. Synthetic data only.
struct NoAppleRoutingTests {
    @MainActor private func finish(_ directions: AppleRecallDirections) async {
        for _ in 0..<500 where directions.isRunning { try? await Task.sleep(for: .milliseconds(10)) }
    }
    private func plan(trip: UUID, movements: [UUID]) throws -> RecallOnlineRoadPlan {
        let start = Date(timeIntervalSince1970: 5_000_000)
        let modes: [TravelMode] = [.walking, .road, .flight, .ferry]
        let requests = try zip(movements, modes).enumerated().map { index, pair in
            let begin = start.addingTimeInterval(Double(index) * 3600)
            let points = try (0...2).map { step in
                RecallRouteWaypoint(id: UUID(), coordinate: try GeoCoordinate(latitude: 10 + Double(index), longitude: 20 + Double(step) * 0.01),
                    time: begin.addingTimeInterval(Double(step) * 600), basis: .sourceObservation)
            }
            return RecallOnlineRoadPlan.Request(id: "hop\(index)", movementID: pair.0, stageID: nil, mode: pair.1, points: points,
                exclusions: [], humanSelectedMode: false, start: begin, end: begin.addingTimeInterval(1200))
        }
        return RecallOnlineRoadPlan(tripID: trip, tripRevisionID: UUID(), analysisID: UUID(), fingerprint: "fixture",
            requests: requests, warnings: [])
    }
    private struct Drawn: Equatable {
        let lines: [String]
        let guesses: [TravelMode?]
        let hops: Int
    }
    @MainActor private func drawn(_ value: RecallOnlineRoadPlan) async -> Drawn {
        let directions = AppleRecallDirections()
        directions.load(value)
        directions.show(pane: AppleRecallDirections.dayPane, intervals: [DateInterval(start: value.requests[0].start, end: value.requests[3].end)])
        await finish(directions)
        return Drawn(lines: directions.lines.map { "\($0.requestID):\($0.mode.rawValue):\($0.geometry.count)" },
            guesses: value.requests.map(directions.rowGuess), hops: directions.unknownHops(coversKey: "none") { [] }.table.hops.count)
    }

    /// (a) A trip whose Apple approval is still stored draws exactly as a trip that never had one: the
    /// approval only says whether the map search may also ask Apple.
    @MainActor @Test func aTripOnceApprovedForAppleDrawsAsOneThatNeverWas() async throws {
        let suite = "NoAppleRoutingTests." + UUID().uuidString
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let approved = UUID(), never = UUID()
        defaults.set(true, forKey: AppleLookupConsent.enabledKey)
        defaults.set([approved.uuidString: "appleOnly"], forKey: AppleLookupConsent.sourcesKey)
        #expect(AppleLookupConsent.allows(trip: approved, defaults: defaults) && !AppleLookupConsent.allows(trip: never, defaults: defaults))
        let movements = [UUID(), UUID(), UUID(), UUID()]
        let once = await drawn(try plan(trip: approved, movements: movements))
        let not = await drawn(try plan(trip: never, movements: movements))
        #expect(once == not)
        // The walk and the drive have no road here: no line, and "?" in their rows. The flight and the boat are drawn here.
        #expect(once.lines.map { $0.split(separator: ":")[0] } == ["hop2", "hop3"])
        #expect(once.guesses == [nil, nil, .flight, .ferry])
        // The stored choice is left as it was.
        #expect(defaults.dictionary(forKey: AppleLookupConsent.sourcesKey) as? [String: String] == [approved.uuidString: "appleOnly"])
    }

    /// The stored consent needs both Settings' old switch and the trip's approval, in either form it was kept.
    @Test func appleLookupsNeedTheOldSwitchAndTheTripsApproval() throws {
        let suite = "NoAppleRoutingTests." + UUID().uuidString
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let first = UUID(), legacy = UUID()
        defaults.set([legacy.uuidString], forKey: AppleLookupConsent.legacyApprovedKey)
        #expect(!AppleLookupConsent.allows(trip: legacy, defaults: defaults))
        defaults.set(true, forKey: AppleLookupConsent.enabledKey)
        #expect(AppleLookupConsent.allows(trip: legacy, defaults: defaults))
        defaults.removeObject(forKey: AppleLookupConsent.legacyApprovedKey)
        defaults.set([first.uuidString: "appleFirst"], forKey: AppleLookupConsent.sourcesKey)
        #expect(AppleLookupConsent.allows(trip: first, defaults: defaults) && !AppleLookupConsent.allows(trip: legacy, defaults: defaults))
        #expect(!AppleLookupConsent.allows(trip: nil, defaults: defaults) && !AppleLookupConsent.allows(trip: UUID(), defaults: defaults))
    }

    /// The stored consent reads as the earlier build's start-up left it: an owner who once picked
    /// OpenStreetMap for every trip approved none, and where the oldest list of approved trips is still
    /// kept, a trip it leaves out is not approved whatever the newer list says.
    @Test func appleLookupsFollowWhatTheEarlierBuildMadeOfOlderChoices() throws {
        let suite = "NoAppleRoutingTests." + UUID().uuidString
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let listed = UUID(), newer = UUID()
        defaults.set(true, forKey: AppleLookupConsent.enabledKey)
        defaults.set([listed.uuidString: "appleOnly", newer.uuidString: "appleFirst"], forKey: AppleLookupConsent.sourcesKey)
        defaults.set([listed.uuidString], forKey: AppleLookupConsent.legacyApprovedKey)
        #expect(AppleLookupConsent.allows(trip: listed, defaults: defaults))
        #expect(!AppleLookupConsent.allows(trip: newer, defaults: defaults))
        defaults.removeObject(forKey: AppleLookupConsent.legacyApprovedKey)
        #expect(AppleLookupConsent.allows(trip: newer, defaults: defaults))
        defaults.set("openStreetMap", forKey: "recall.directions.provider.v2")
        #expect(!AppleLookupConsent.allows(trip: listed, defaults: defaults) && !AppleLookupConsent.allows(trip: newer, defaults: defaults))
        // Read only: nothing stored is changed.
        #expect(defaults.string(forKey: "recall.directions.provider.v2") == "openStreetMap")
        #expect(defaults.dictionary(forKey: AppleLookupConsent.sourcesKey)?.count == 2)
    }

    /// (b) No source file builds an Apple directions request: the request type is gone, and nothing names it.
    @Test func noSourceFileBuildsAnAppleDirectionsRequest() throws {
        let sources = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("Sources")
        let files = try #require(FileManager.default.enumerator(at: sources, includingPropertiesForKeys: nil))
            .compactMap { $0 as? URL }.filter { $0.pathExtension == "swift" }
        #expect(files.count > 100)
        let naming = try files.filter { try String(contentsOf: $0, encoding: .utf8).contains("MKDirections") }
        #expect(naming.isEmpty, "\(naming.map(\.lastPathComponent))")
    }

    /// The stored Apple approval gates only lookups (an area's name, the map search), never a line, a row's
    /// mode or a "?": every line naming it sits beside an area-name request or the Apple map search.
    @Test func theAppleApprovalGatesOnlyAreaNamesAndMapSearch() throws {
        let sources = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("Sources")
        let files = try #require(FileManager.default.enumerator(at: sources, includingPropertiesForKeys: nil))
            .compactMap { $0 as? URL }.filter { $0.pathExtension == "swift" }
        let lookups = ["areaNames", "AppleMapSearchSource", "RecallAreaNames.key", "place.town", "AppleLookupConsent.allows",
            "enum AppleLookupConsent", "///"]
        var stray: [String] = []
        for file in files {
            let lines = try String(contentsOf: file, encoding: .utf8).components(separatedBy: .newlines)
            for (index, line) in lines.enumerated() where line.contains("appleLookupsPermitted") || line.contains("AppleLookupConsent") {
                if !lookups.contains(where: line.contains) { stray.append("\(file.lastPathComponent):\(index + 1)") }
            }
        }
        #expect(stray.isEmpty, "\(stray)")
    }
}
