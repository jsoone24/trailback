import SwiftUI
import JourneyCore

enum RecallStageText {
    static func connectionGap(_ gap: TransitRouteOption.UnrepresentedConnection) -> String {
        switch gap {
        case .approach: String(localized: "탑승 지점까지의 접근")
        case .transfer: String(localized: "하차 후 다음 탑승 지점까지의 이동")
        case .egress: String(localized: "최종 하차 이후의 이동")
        }
    }
    /// The mode's one name, the same table the menus and the trip editor read.
    static func mode(_ mode: TravelMode) -> String { RecallUnknownHopText.choiceTitle(mode) }
    /// A saved move's mode in words: for 기타 (`.unknown` with the owner's `other` name) the name.
    static func mode(_ mode: TravelMode, other: String?) -> String {
        if mode == .unknown, let other { RecallOtherMode.text(other) } else { self.mode(mode) }
    }
    /// The same for help and accessibility: "기타 · 케이블카" for 기타.
    static func spokenMode(_ mode: TravelMode, other: String?) -> String {
        if mode == .unknown, let other { RecallOtherMode.spoken(other) } else { self.mode(mode) }
    }
    /// A saved move's symbol: the neutral `RecallOtherMode.symbol` for 기타.
    static func symbol(_ mode: TravelMode, other: String?) -> String {
        mode == .unknown && other != nil ? RecallOtherMode.symbol : symbol(mode)
    }
    /// "850 m", "4.2 km", "23 km".
    static func distance(_ meters: Double) -> String {
        guard meters.isFinite, meters >= 0 else { return String(localized: "거리 미확인") }
        if meters < 1000 { return String(format: "%.0f m", meters) }
        return meters < 10_000 ? String(format: "%.1f km", meters / 1000) : String(format: "%.0f km", meters / 1000)
    }
    static func symbol(_ mode: TravelMode) -> String {
        switch mode {
        case .road: "car"; case .walking: "figure.walk"; case .cycling: "bicycle"
        case .rail: "tram"; case .flight: "airplane"; case .ferry: "ferry"; case .unknown: "questionmark.circle"
        }
    }
    /// The mode's symbol for a direction mark on the map: a side or top view, so it can face the way
    /// the run goes. Car and rail use their side views; the menus keep `symbol(_:)`.
    static func mapSymbol(_ mode: TravelMode) -> String {
        switch mode {
        case .road: "car.side.fill"; case .rail: "train.side.front.car"
        case .ferry: "ferry.fill"
        // Only a 기타 move's line is drawn with no mode the app knows: its neutral mark, never a "?".
        case .unknown: RecallOtherMode.symbol
        default: symbol(mode)
        }
    }

    /// How a mode's map symbol stands so it faces the way the run goes. `screenHeading` is the run's
    /// direction on screen in degrees clockwise from up.
    /// - The side views (walker, bicycle, train) face right at rest and the car's faces left. They turn
    ///   along the run; one facing the other way is mirrored first, so none stands upside down or
    ///   drives backwards.
    /// - The aeroplane, seen from above and pointing right at rest, turns along the run.
    /// - The ferry's symbol is a front view with no side profile to turn: it stays upright, and the
    ///   run's arrows beside it show the way (turned, it would lie on its side or stand upside down).
    /// - "Unknown" stays as drawn.
    static func pose(_ mode: TravelMode, screenHeading: Double) -> (rotation: Double, mirrored: Bool) {
        guard screenHeading.isFinite else { return (0, false) }
        var heading = screenHeading.truncatingRemainder(dividingBy: 360)
        if heading < 0 { heading += 360 }
        switch mode {
        case .unknown: return (0, false)
        case .flight: return (heading - 90, false)
        case .ferry: return (0, false)
        // The car's side view (`car.side.fill`) faces left at rest: mirrored on a rightward run.
        case .road:
            return heading > 180 ? (heading - 270, false) : (heading - 90, true)
        case .walking, .cycling, .rail:
            return heading > 180 ? (heading - 270, true) : (heading - 90, false)
        }
    }

    /// What a photo group's row names its place when its photos have no place of their own but were all
    /// taken in the air (each stands on a flight line, `flightPathPhotoIDs`): the hop to or from them goes
    /// to or from the flight, not to an unconfirmed place. Nil for any other group, including one with an
    /// embedded position, one with a photo on the ground, and one with no episode.
    static func inTheAirTitle(episode: RecallPhotoEpisode.Kind?, photoIDs: [UUID], onFlightPath: Set<UUID>) -> String? {
        guard episode == .unlocated, !photoIDs.isEmpty, photoIDs.allSatisfy(onFlightPath.contains) else { return nil }
        return String(localized: "비행 중")
    }

    /// Whether a day's map opens on the whole day rather than on its largest cluster of places: when the
    /// photos taken in the air are the day's main content, more than the photos with a position on the
    /// ground. A departure or arrival day with a city's worth of photos still opens on the city.
    static func opensOnWholeDay(inTheAir: Int, onTheGround: Int) -> Bool { inTheAir > 0 && inTheAir > onTheGround }

    static func color(_ mode: TravelMode) -> Color {
        switch mode {
        case .road: .blue; case .walking: .orange; case .cycling: .green
        case .rail: .purple; case .flight: .teal; case .ferry: .cyan; case .unknown: .secondary
        }
    }
}

extension RecallMapLayer {
    /// The mode a stored line stands for, as the map's marks read it; nil for a recorded track.
    var travelMode: TravelMode? {
        if let manual = manualMode { return manual }
        if let road = roadMode { return road == .walking ? .walking : road == .cycling ? .cycling : .road }
        guard let raw = transportMode else { return nil }
        if raw == "flight" { return .flight }
        if let mode = TravelMode(rawValue: raw) { return mode }
        switch TransitMode(rawValue: raw) {
        case .ferry: return .ferry
        case .bus, .trolleybus: return .road
        case .unknown, nil: return nil
        default: return .rail
        }
    }
}

/// The map legend's three lines, also drawn beside each move in the itinerary: what the move rests on.
enum RecallHopLook {
    case observed, inferred, unknown
    var stroke: StrokeStyle {
        switch self {
        case .observed: RecallMapStyle.confirmed(selected: false)
        case .inferred: RecallMapStyle.inferred()
        case .unknown: RecallMapStyle.unknown
        }
    }
    var title: String {
        switch self {
        case .observed: String(localized: "확인됨")
        case .inferred: String(localized: "추정")
        case .unknown: String(localized: "미확인")
        }
    }
    /// A short piece of the line, as the legend draws it.
    static func swatch(_ style: StrokeStyle, faint: Bool, width: CGFloat) -> some View {
        Path { $0.move(to: CGPoint(x: 1, y: 4)); $0.addLine(to: CGPoint(x: width - 1, y: 4)) }
            .stroke(Color.primary.opacity(faint ? 0.45 : 0.8), style: style)
            .frame(width: width, height: 8).accessibilityHidden(true)
    }
    var swatch: some View { Self.swatch(stroke, faint: self == .unknown, width: 14) }
}
