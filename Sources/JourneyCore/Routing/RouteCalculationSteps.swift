import Foundation

/// The steps one 경로 다시 찾기 runs through, so each line on the status line says, in the owner's words,
/// which trip it is for and where it is in the whole calculation: "2030년 1월 여행 · 경로 찾는 중 3/7 ·
/// 도로에 맞추는 중 · 43%". The step's own counts ("요청 100/1000") are kept for the line's help.
/// Only the steps that run for this calculation are numbered; a step found to have nothing to do is
/// skipped, and the count that follows it drops by one.
public struct RouteCalculationSteps: Equatable, Sendable {
    /// What is calculated: the whole trip, one day, one corrected photo, or the road of one hop whose
    /// mode the owner saved (`findsRoad` for a walk, drive or ride, which gets its road found first).
    public enum Scope: Equatable, Sendable {
        case wholeTrip, day, photo
        case savedHop(findsRoad: Bool)
    }
    public enum Step: Equatable, CaseIterable, Sendable {
        case analysis, mapData, regionalRoads, scenes, receivedPhotos, ownerRoads, routeFirst, railLines, placeNames, landmarks
        case hopRoad, hopRails
    }
    public let scope: Scope
    /// The trip's name, which leads every line, since the line shows on every screen.
    public let trip: String?
    public private(set) var steps: [Step]
    /// Names this calculation, so a count it reports after it ended is not shown on the next one's line.
    public let run = UUID()

    /// `analyzes` is false when the analysis on file is current and only the roads are matched again;
    /// `readsScenes` when 사진 장면 읽기 is on and the photos at either end of each move may be read.
    public init(scope: Scope, trip: String? = nil, analyzes: Bool = true, readsScenes: Bool) {
        self.scope = scope
        self.trip = trip.flatMap { $0.isEmpty ? nil : $0 }
        switch scope {
        case .wholeTrip:
            // The photo reading is last: the routes are drawn before it, and its findings redo only their own moves.
            steps = [.analysis, .mapData, .regionalRoads, .receivedPhotos, .ownerRoads, .routeFirst, .railLines, .placeNames, .landmarks, .scenes]
        case .day:
            steps = [.analysis, .regionalRoads, .ownerRoads, .railLines, .placeNames, .landmarks, .scenes]
        case .photo:
            steps = [.analysis, .regionalRoads, .ownerRoads, .railLines, .placeNames, .landmarks]
        case .savedHop(let findsRoad):
            steps = findsRoad ? [.hopRoad, .hopRails] : [.hopRails]
        }
        if !analyzes { skip(.analysis) }
        if !readsScenes { skip(.scenes) }
    }

    /// The step does not run in this calculation after all (nothing to read, no journey to match).
    public mutating func skip(_ step: Step) { steps.removeAll { $0 == step } }

    /// Where `step` is in the calculation, counting from 1; nil for a step that does not run.
    public func position(of step: Step) -> (number: Int, count: Int)? {
        steps.firstIndex(of: step).map { ($0 + 1, steps.count) }
    }

    /// What the calculation is called on the status line.
    public var title: String {
        if case .savedHop = scope { return String(localized: "고른 수단으로 다시 그리는 중") }
        return String(localized: "경로 찾는 중")
    }

    /// The status line of `step`: the trip, its place in the calculation, what it does (`doing` in place
    /// of the step's own words for a part of it), and how far it has got, as a percentage, when there is a count.
    public func line(_ step: Step, doing: String? = nil, done: Int? = nil, total: Int? = nil) -> String {
        var parts = trip.map { [$0] } ?? []
        parts.append(position(of: step).map { "\(title) \($0.number)/\($0.count)" } ?? title)
        parts.append(doing ?? Self.name(step))
        if let fraction = Self.fraction(done: done, total: total) { parts.append("\(Int(fraction * 100))%") }
        return parts.joined(separator: " · ")
    }

    /// The count behind the line's percentage, for its help: "요청 100/1000"; nil without a count.
    public func detail(_ step: Step, done: Int? = nil, total: Int? = nil) -> String? {
        guard let total, total > 0 else { return nil }
        return "\(Self.unit(step)) \(min(max(done ?? 0, 0), total))/\(total)"
    }

    /// How far `step` has got, from 0 to 1, when there is a count.
    public static func fraction(done: Int?, total: Int?) -> Double? {
        guard let total, total > 0 else { return nil }
        return Double(min(max(done ?? 0, 0), total)) / Double(total)
    }

    /// A line's help: the count behind its percentage, kept only while the line still shows `line`.
    public struct LineHelp: Equatable {
        public let line: String
        public let help: String
        public init(line: String, help: String) { self.line = line; self.help = help }
        /// The help for `shown`, the line on screen now; empty once another line took its place.
        public func help(for shown: String) -> String { shown == line ? help : "" }
    }

    /// What a line last showed of a calculation, so a stream of counts redraws it a few times a second.
    public struct Shown: Equatable, Sendable {
        public let run: UUID
        public let step: Step
        public let doing: String?
        public let done: Int?
        public let total: Int?
        public let at: Date
        public init(run: UUID, step: Step, doing: String?, done: Int?, total: Int?, at: Date) {
            self.run = run; self.step = step; self.doing = doing; self.done = done; self.total = total; self.at = at
        }
        public var percent: Int? { RouteCalculationSteps.fraction(done: done, total: total).map { Int($0 * 100) } }
    }
    /// Whether `next` is shown in place of `last`: always for another calculation, step or part of a
    /// step, the end of a count and each whole percent; otherwise at most every `spacing` seconds.
    public static func shows(_ next: Shown, after last: Shown?, spacing: TimeInterval = 0.25) -> Bool {
        guard let last, last.run == next.run, last.step == next.step, last.doing == next.doing else { return true }
        if let total = next.total, next.done == total { return true }
        return next.percent != last.percent || next.at.timeIntervalSince(last.at) >= spacing
    }

    public static func name(_ step: Step) -> String {
        switch step {
        case .analysis: String(localized: "사진에서 이동 찾는 중")
        case .mapData: String(localized: "도로 지도 받는 중")
        case .regionalRoads, .ownerRoads, .routeFirst, .hopRoad: String(localized: "도로에 맞추는 중")
        case .scenes: String(localized: "사진 장면 읽는 중")
        case .receivedPhotos: String(localized: "받은 사진 위치 맞추는 중")
        case .railLines, .hopRails: String(localized: "기차 이동 찾는 중")
        case .placeNames: String(localized: "장소 이름 찾는 중")
        case .landmarks: String(localized: "명소 찾는 중")
        }
    }

    /// What a step counts, for the line's help: "여정 120/310".
    public static func unit(_ step: Step) -> String {
        switch step {
        case .mapData, .landmarks: String(localized: "지역")
        case .regionalRoads: String(localized: "요청")
        case .scenes, .receivedPhotos: String(localized: "사진")
        case .placeNames: String(localized: "step.unit.places", defaultValue: "장소")
        case .routeFirst: String(localized: "여정")
        case .analysis, .ownerRoads, .railLines, .hopRoad, .hopRails: String(localized: "구간")
        }
    }
}
