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

    /// A line the core drew (`RecallLocalLines`), with its overlay made once.
    init(_ line: RecallLocalLine) {
        let points = line.geometry.map { CLLocationCoordinate2D(latitude: $0.latitude, longitude: $0.longitude) }
        self.init(id: line.id, requestID: line.requestID, movementID: line.movementID, mode: line.mode, start: line.start, end: line.end,
                  geometry: line.geometry, polyline: MKPolyline(coordinates: points, count: points.count),
                  expectedTravelTime: line.expectedTravelTime, provider: line.provider.flatMap { AppleRecallDirections.Provider(rawValue: $0.rawValue) })
    }
    init(id: String, requestID: String, movementID: UUID, mode: TravelMode, start: Date, end: Date, geometry: [GeoCoordinate],
         polyline: MKPolyline, expectedTravelTime: TimeInterval, provider: AppleRecallDirections.Provider? = nil) {
        self.id = id; self.requestID = requestID; self.movementID = movementID; self.mode = mode; self.start = start; self.end = end
        self.geometry = geometry; self.polyline = polyline; self.expectedTravelTime = expectedTravelTime; self.provider = provider
    }
    /// The line without its overlay, as the core reads it.
    var local: RecallLocalLine {
        RecallLocalLine(id: id, requestID: requestID, movementID: movementID, mode: mode, start: start, end: end, geometry: geometry,
                        expectedTravelTime: expectedTravelTime, provider: provider.flatMap { RecallLocalLine.Provider(rawValue: $0.rawValue) })
    }

    func isVisible(in scope: RecallMapDayScope, through cursor: Date?) -> Bool {
        scope.overlaps(start: start, end: end) && (cursor.map { end <= $0 } ?? true)
    }
}

extension AppleRecallRouteLine {
    // The rules live in the core, where every screen reads them (RecallLocalLines).
    static func mayReplace(_ layer: RecallMapLayer) -> Bool { RecallLocalLines.mayReplace(layer) }
    static func replacedGuesses(_ layers: [RecallMapLayer], by lines: [AppleRecallRouteLine], previewing: Set<String>) -> Set<String> {
        RecallLocalLines.replacedGuesses(layers, by: lines.map(\.local), previewing: previewing)
    }
    static func leftToLinks(_ line: AppleRecallRouteLine, chosen: Bool) -> Bool { RecallLocalLines.leftToLinks(line.local, chosen: chosen) }
    static func drawnHere(_ line: AppleRecallRouteLine) -> Bool { line.mode == .ferry || line.mode == .unknown }
    /// The stored routes a "?" hop gives way to, by time: those drawn over it on the day map (the map
    /// and the itinerary read the same hops).
    static func hopCovers(_ layers: [RecallMapLayer]) -> [(start: Date, end: Date)] {
        layers.filter { $0.kind != .sampleTrace && $0.geometry.count >= 2 && $0.end > $0.start && !$0.isUnreviewedFlightHop }
            .map { (start: $0.start, end: $0.end) }
    }
    static func covers(_ start: Date, _ end: Date, with lines: [AppleRecallRouteLine]) -> Bool {
        RecallLocalLines.covers(start, end, with: lines.map(\.local))
    }
}
