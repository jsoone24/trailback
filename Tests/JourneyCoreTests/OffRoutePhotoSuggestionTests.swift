import Foundation
import Testing
@testable import JourneyCore

struct OffRoutePhotoSuggestionTests {
    private func fix(_ minutes: Double, _ latitude: Double, _ longitude: Double) throws -> OffRoutePhotoSuggestion.Fix {
        .init(time: Date(timeIntervalSince1970: 1_000_000 + minutes * 60), coordinate: try GeoCoordinate(latitude: latitude, longitude: longitude))
    }

    /// The place suggestion is where the traveller was at that time; the time suggestion is when the
    /// traveller was near the recorded position.
    @Test func suggestsThePlaceOfTheNearestTimeAndTheTimeOfTheNearestPlace() throws {
        let others = [try fix(0, 10, 10), try fix(50, 10.01, 10), try fix(3_000, 20.001, 20)]
        let suggestion = OffRoutePhotoSuggestion.suggest(for: try fix(55, 20, 20), among: others)
        #expect(suggestion.place == others[1])
        #expect(suggestion.visit == others[2])
    }

    /// A place the traveller never came near gives no time suggestion, and no other photos give nothing.
    @Test func offersNoTimeWithoutANearbyPhotoAndNothingWithoutPhotos() throws {
        let photo = try fix(55, 20, 20)
        let far = OffRoutePhotoSuggestion.suggest(for: photo, among: [try fix(0, 10, 10)])
        #expect(far.place != nil && far.visit == nil)
        #expect(OffRoutePhotoSuggestion.suggest(for: photo, among: []) == .init(place: nil, visit: nil))
    }

    /// A burst of rough guesses does not vouch for itself: the nearest photo in time that the map would
    /// draw is the witness, unless a rough one has an estimate or the owner kept it.
    @Test func roughNeighboursAreNoWitnessUnlessPlacedOrKept() throws {
        let good = UUID(), roughA = UUID(), roughB = UUID()
        let base = Date(timeIntervalSince1970: 1_000_000)
        let places = [good: try GeoCoordinate(latitude: 10, longitude: 10), roughA: try GeoCoordinate(latitude: 10.2, longitude: 10.2),
                      roughB: try GeoCoordinate(latitude: 10.3, longitude: 10.3)]
        let times = [good: base, roughA: base.addingTimeInterval(120), roughB: base.addingTimeInterval(150)]
        let recorded = [good, roughA, roughB].map { id in
            PhotoFixFusion.Fix(id: id, time: times[id]!, coordinate: places[id]!, camera: "Synthetic", accuracyMeters: id == good ? 10 : 3_000)
        }
        let located = recorded.map { (id: $0.id, fix: OffRoutePhotoSuggestion.Fix(time: $0.time, coordinate: $0.coordinate)) }
        func place(estimates: [UUID: GeoCoordinate] = [:], kept: Set<UUID> = []) -> OffRoutePhotoSuggestion.Fix? {
            let witnesses = OffRoutePhotoSuggestion.witnesses(recorded: recorded, located: located, estimates: estimates, kept: kept, excluded: [])
            return OffRoutePhotoSuggestion.suggest(for: .init(time: times[roughB]!, coordinate: places[roughB]!),
                among: witnesses.filter { $0.id != roughB }.map(\.fix)).place
        }
        #expect(place()?.coordinate == places[good])
        let estimate = try GeoCoordinate(latitude: 10.01, longitude: 10.01)
        #expect(place(estimates: [roughA: estimate])?.coordinate == estimate)
        #expect(place(kept: [roughA])?.coordinate == places[roughA])
        #expect(OffRoutePhotoSuggestion.witnesses(recorded: recorded, located: located, estimates: [:], kept: [], excluded: [good]).isEmpty)
    }
}

