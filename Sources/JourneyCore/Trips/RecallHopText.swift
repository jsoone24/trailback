import Foundation

/// A hop's line in the itinerary: "07:20 → 07:51 · 가 → 나 · 7.8km".
public enum RecallHopCaption {
    /// When the hop leaves and arrives; one time when both fall in the same minute.
    public static func times(_ start: Date, _ end: Date, zoneID: String, endZoneID: String? = nil) -> String {
        let from = RecallWords.time(start, zoneID: zoneID), to = RecallWords.time(end, zoneID: endZoneID ?? zoneID)
        return from == to ? from : "\(from) → \(to)"
    }
    public static func text(times: String, places: String, distance: String) -> String {
        [times, places, distance].filter { !$0.isEmpty }.joined(separator: " · ")
    }
    /// The row's distance, after a 기타 move's name (`RecallOtherMode`): "케이블카 · 1.2km". The name
    /// says how the move was travelled where a mode's icon says it for the others.
    public static func distance(_ distance: String, other: String?) -> String {
        other.map { RecallOtherMode.text($0) + " · " + distance } ?? distance
    }
    /// A ride's legs with their modes and distances, in order: "도보 160m → 차량 3.0km → 도보 400m".
    public static func legs(_ legs: [AccessLegs.Leg], mode: TravelMode) -> String {
        legs.map { RecallUnknownHopText.choiceTitle($0.walks ? .walking : mode) + " " + PlannedRouteText.distance($0.meters) }.joined(separator: " → ")
    }
}

/// How a hop's row reads its move, the same on every screen (the Mac app's `ArchiveStore.hopRow` and
/// `AppleRecallDirections.rowGuess`).
public enum RecallHopRead {
    /// The mode a hop's row shows and the line beside it, as the map draws the move: the mode chosen or
    /// drawn (`current`, `drawn`), else what the map draws over it (`shown`), else the app's first guess
    /// (`guess`), else "?". The line is solid for a confirmed route, dashed for an inferred one and faint
    /// where nothing is drawn or the hop is one the directions left unconnected (`unconnected`).
    public static func row(current: TravelMode?, drawn: TravelMode?, shown: (mode: TravelMode, look: RecallHopLook)?,
                           guess: TravelMode?, unconnected: Bool) -> (mode: TravelMode, look: RecallHopLook) {
        let mode = current ?? shown?.mode ?? guess ?? .unknown
        let look: RecallHopLook
        if unconnected { look = .unknown }
        else if let shown, current == nil || current == shown.mode { look = shown.look }
        else if current != nil, current == drawn { look = .inferred }
        else { look = .unknown }
        return (mode, look)
    }

    /// The app's own first guess a hop's row shows when nothing chosen, saved or drawn says how it was
    /// travelled. A walk, drive or ride is drawn only by a road saved on this computer; without one the row
    /// shows "?" rather than a mode that reads as set.
    public static func guess(_ mode: TravelMode?) -> TravelMode? {
        guard let mode, mode != .unknown, ![.walking, .road, .cycling].contains(mode) else { return nil }
        return mode
    }
}
