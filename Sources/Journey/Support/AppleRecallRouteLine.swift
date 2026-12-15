import Foundation
import MapKit
import JourneyCore

/// A line drawn on this Mac for a hop of the open trip (a train, flight, ferry or 기타 move). Never saved:
/// deliberately absent from archive and export models.
struct AppleRecallRouteLine: Identifiable {
    let id: String
    let requestID: String
    let movementID: UUID
    let mode: TravelMode
    let start: Date
    let end: Date
    let geometry: [GeoCoordinate]
    let polyline: MKPolyline
    let expectedTravelTime: TimeInterval
    /// Drawn along the retained OpenStreetMap railway; nil for a flight's curve, a boat or a 기타 move.
    var provider: AppleRecallDirections.Provider? = nil

    func isVisible(in scope: RecallMapDayScope, through cursor: Date?) -> Bool {
        scope.overlaps(start: start, end: end) && (cursor.map { end <= $0 } ?? true)
    }
}

extension AppleRecallRouteLine {
    /// A road saved as a guess (dashed), which a line drawn here for the same hop may replace.
    static func mayReplace(_ layer: RecallMapLayer) -> Bool {
        layer.roadProposalID != nil && layer.kind == .unreviewedHypothesis
    }
    /// The saved road guesses lines drawn here take the place of, by layer id: those the lines run over
    /// from end to end, and those a mode the owner is trying out runs over.
    static func replacedGuesses(_ layers: [RecallMapLayer], by lines: [AppleRecallRouteLine],
                                previewing: Set<String>) -> Set<String> {
        let replacing = lines.filter(drawnHere)
        guard !replacing.isEmpty else { return [] }
        var replaced = Set<String>()
        for layer in layers where mayReplace(layer) {
            let over = replacing.filter { $0.start < layer.end && $0.end > layer.start }
            guard !over.isEmpty else { continue }
            if over.contains(where: { previewing.contains($0.requestID) }) || covers(layer.start, layer.end, with: over) {
                replaced.insert(layer.id)
            }
        }
        return replaced
    }
    /// A flight the app guessed for a single move it reads as in the air. The links draw the whole flight
    /// as one curve over that time (`RecallConnectorBuilder`), so this line is not drawn and covers
    /// nothing: a short hop's own curve would cut that flight in pieces. A flight the owner chose is drawn.
    static func leftToLinks(_ line: AppleRecallRouteLine, chosen: Bool) -> Bool {
        line.mode == .flight && !chosen
    }
    /// A line drawn here that takes the place of a saved road guess on every map: a boat on the water,
    /// whose photos lie off the streets the guess drove along, and a 기타 move's straight line (the owner
    /// said it took no road).
    static func drawnHere(_ line: AppleRecallRouteLine) -> Bool {
        line.mode == .ferry || line.mode == .unknown
    }
    /// The stored routes a "?" hop gives way to, by time: those drawn over it on the day map (the map
    /// and the itinerary read the same hops).
    static func hopCovers(_ layers: [RecallMapLayer]) -> [(start: Date, end: Date)] {
        layers.filter { $0.kind != .sampleTrace && $0.geometry.count >= 2 && $0.end > $0.start && !$0.isUnreviewedFlightHop }
            .map { (start: $0.start, end: $0.end) }
    }
    /// Whether `lines` together run over all of `start...end`, a second's rounding aside.
    static func covers(_ start: Date, _ end: Date, with lines: [AppleRecallRouteLine]) -> Bool {
        var reached = start
        for line in lines.sorted(by: { $0.start < $1.start }) {
            guard line.start <= reached.addingTimeInterval(1) else { return false }
            reached = max(reached, line.end)
        }
        return !lines.isEmpty && reached >= end.addingTimeInterval(-1)
    }
}
