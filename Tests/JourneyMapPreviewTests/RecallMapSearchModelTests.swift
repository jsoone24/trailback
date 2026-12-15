import Foundation
import Testing
@testable import Journey
@testable import JourneyCore

/// The trip map's search field: every search it starts ends, the same text searched again included.
/// Synthetic places only.
@Suite(.serialized) @MainActor struct RecallMapSearchModelTests {
    private func settled(_ model: RecallMapSearchModel) async throws -> Bool {
        let deadline = ContinuousClock.now + .seconds(5)
        while model.isSearching, ContinuousClock.now < deadline { try await Task.sleep(for: .milliseconds(20)) }
        return !model.isSearching
    }

    @Test func theSameTextSearchedAgainStillEnds() async throws {
        let here = try GeoCoordinate(latitude: 1, longitude: 1)
        let search = PlaceSearch(sources: [PlaceSearchListSource([
            PlaceSearchCandidate(id: "trip", names: ["Ardenvale Lodge"], title: "Ardenvale Lodge", kind: .tripPlace, coordinate: here)])])
        let model = RecallMapSearchModel()
        model.text = "Ardenvale Lodge"
        model.run(search, context: PlaceSearchContext())
        #expect(try await settled(model))
        #expect(model.results.map(\.id) == ["trip"])
        // A letter typed and taken back before its answer: the search for the earlier text runs again.
        model.text = "Ardenvale Lodgex"
        model.run(search, context: PlaceSearchContext())
        model.text = "Ardenvale Lodge"
        model.run(search, context: PlaceSearchContext())
        #expect(model.isSearching)
        #expect(try await settled(model))
        #expect(model.results.map(\.id) == ["trip"])
        // Nothing found ends too, so the list can say so.
        model.text = "Nowhere"
        model.run(search, context: PlaceSearchContext())
        #expect(try await settled(model))
        #expect(model.results.isEmpty)
    }

    /// A row's second line says the name the query matched only when the row does not show it already.
    @Test func aRowDoesNotRepeatANameItAlreadyShows() throws {
        let here = try GeoCoordinate(latitude: 1, longitude: 1)
        let names = OfflineNames(name: "Plaza Tormié", ko: "토르미에 광장", en: "Tormie Square")
        let square = PlaceSearchCandidate(id: "place:1", names: ["Plaza Tormié", "토르미에 광장", "Tormie Square"], title: "토르미에 광장", kind: .landmark,
                                          placeClass: .square, coordinate: here, placeNames: names)
        func row(_ text: String, _ place: PlaceSearchCandidate) throws -> PlaceSearchResult {
            try #require(PlaceSearchRanking.rank([place], query: PlaceSearchQuery(text)).first)
        }
        #expect(RecallMapSearchText.original(square) == "Plaza Tormié")
        // Found by its title: the kind alone.
        #expect(RecallMapSearchText.detail(try row("토르미에", square)) == "광장")
        // Found by the local name the row shows after its title, however it was typed: not said again.
        let local = try row("plaza tormie", square)
        #expect(local.matchedName == "Plaza Tormié" && RecallMapSearchText.detail(local) == "광장")
        // Found by a third name the row does not show: said.
        #expect(RecallMapSearchText.detail(try row("tormie square", square)) == "광장 · Tormie Square")
        // The local name gives way to the place's own detail, as a title match does.
        var airport = PlaceSearchCandidate(id: "airport:1", names: ["Аэропорт Зорвамик", "조르바믹 공항", "ZVK"], title: "조르바믹 공항", kind: .airport,
                                           coordinate: here, detail: "ZVK", placeNames: OfflineNames(name: "Аэропорт Зорвамик", ko: "조르바믹 공항"))
        #expect(RecallMapSearchText.detail(try row("зорвамик", airport)) == "공항 · ZVK")
        // A place that came without the store's names shows one name, and says the matched one as before.
        airport.placeNames = nil
        #expect(RecallMapSearchText.original(airport) == nil)
        #expect(RecallMapSearchText.detail(try row("зорвамик", airport)) == "공항 · Аэропорт Зорвамик")
    }
}
