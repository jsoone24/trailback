import Foundation

/// Decides which recorded photo positions to believe by reading several cameras together.
///
/// No single photo's GPS is trusted on its own. A camera that tags photos through a phone
/// link often keeps writing the last position it was given: the same coordinate, to the
/// last digit, on photo after photo while the traveller walks on. Seen alone, each of those
/// photos looks located. Seen next to another camera that kept moving over the same minutes,
/// the frozen run is a single old reading repeated, and the moving camera is the witness.
///
/// The rule is deliberately narrow so that it never overrules honest evidence:
/// - only a *frozen run* is questioned: one camera, one exact coordinate, two or more photos
///   spanning at least a minute;
/// - a photo in the run is set aside only when witnesses from another camera, just before and
///   just after it, place the journey somewhere else;
/// - two cameras that merely disagree, each with its own varying positions, are left alone:
///   they may be two people;
/// - when the other cameras do not agree among themselves, nothing is decided.
public enum PhotoFixFusion {
    public struct Fix: Equatable, Sendable {
        public let id: UUID
        public let time: Date
        public let coordinate: GeoCoordinate
        /// A label for the recording device, such as the camera model. Not a unique identity.
        public let camera: String
        /// The error the device itself recorded for this position, in metres, when it recorded one.
        public let accuracyMeters: Double?
        /// When the device took the position, from the photo's GPS time stamp (UTC), when it wrote one. Read
        /// only by the map's check for readings that were not refreshed (`unrefreshedFixes`); the route's
        /// stored evidence never sets it, so what it holds is the same with or without it.
        public let fixTime: Date?
        public init(id: UUID, time: Date, coordinate: GeoCoordinate, camera: String, accuracyMeters: Double? = nil, fixTime: Date? = nil) {
            self.id = id; self.time = time; self.coordinate = coordinate; self.camera = camera; self.accuracyMeters = accuracyMeters
            self.fixTime = fixTime
        }
    }

    /// A position set aside as a repeated old reading, with what the other camera says instead.
    public struct StaleFix: Equatable, Sendable {
        public let id: UUID
        /// Where the witnesses place the journey at this photo's time.
        public let estimate: GeoCoordinate
        public let radiusMeters: Double
        /// The witnesses the estimate comes from: the nearest moving fix before and after.
        public let before: UUID?
        public let after: UUID?
        /// How far the recorded position is from the estimate.
        public let offsetMeters: Double
        /// The frozen run this photo belongs to.
        public let runCount: Int
        public let runSeconds: TimeInterval
        /// When the run froze: its first reading's time.
        public let runStart: Date
    }

    /// A position the device itself marked as a rough guess: a phone that has just left flight
    /// mode, or is indoors, places itself from a distant cell tower and says so in the error it
    /// records. The coordinate looks as exact as any other, so it is only the stated error that
    /// tells a guess from a reading.
    public struct CoarseFix: Equatable, Sendable {
        public let id: UUID
        public let accuracyMeters: Double
        /// Where precise readings close in time place the journey, when they agree with the guess.
        public let estimate: GeoCoordinate?
        public let radiusMeters: Double
        public let before: UUID?
        public let after: UUID?
    }

    /// Above this stated error a position is a region, not a place on a route.
    public static let coarseAccuracyMeters = 1_000.0
    static let preciseAccuracyMeters = 200.0
    static let coarseWindow: TimeInterval = 60 * 60
    /// A precise reading of the same device this close in time places a rough guess wherever it lies.
    static let coarseMomentSeconds: TimeInterval = 120

    public static func coarseFixes(_ input: [Fix]) -> [CoarseFix] { coarseFixes(input, frozen: Set(staleFixes(input).map(\.id))) }

    /// `coarseFixes`, with the ids of `staleFixes(input)` given.
    static func coarseFixes(_ input: [Fix], frozen: Set<UUID>) -> [CoarseFix] {
        let (fixes, precise) = coarseReadings(input, frozen: frozen)
        return coarseFixes(fixes[...], precise: precise)
    }

    /// The readings in time order and, among them, the witnesses a rough guess is placed by.
    static func coarseReadings(_ input: [Fix], frozen: Set<UUID>) -> (fixes: [Fix], precise: [Fix]) {
        let fixes = input.sorted { $0.time == $1.time ? $0.id.uuidString < $1.id.uuidString : $0.time < $1.time }
        // A witness is a reading with no stated error or a small one, and not itself a repeated old reading.
        return (fixes, fixes.filter { ($0.accuracyMeters ?? 0) <= preciseAccuracyMeters && !frozen.contains($0.id) })
    }

    /// The rough guesses among `fixes` (a stretch of `coarseReadings`' readings), each placed by the
    /// witnesses `precise` alone: stretches read apart give, joined in order, what the whole gives.
    static func coarseFixes(_ fixes: ArraySlice<Fix>, precise: [Fix]) -> [CoarseFix] {
        var result: [CoarseFix] = []
        // The first witness not before the stretch's first reading, as reading from the start reaches it.
        var next = 0
        if let first = fixes.first {
            var high = precise.count
            while next < high { let mid = (next + high) / 2; if precise[mid].time < first.time { next = mid + 1 } else { high = mid } }
        }
        for fix in fixes {
            guard let accuracy = fix.accuracyMeters, accuracy > coarseAccuracyMeters else { continue }
            while next < precise.count, precise[next].time < fix.time { next += 1 }
            // The true place lies inside the stated error, so a witness outside it is about somewhere else.
            func usable(_ witness: Fix) -> Bool {
                abs(witness.time.timeIntervalSince(fix.time)) <= coarseWindow && GeoMath.distance(witness.coordinate, fix.coordinate) <= accuracy
            }
            var before = next > 0 && usable(precise[next - 1]) ? precise[next - 1] : nil
            var after = next < precise.count && usable(precise[next]) ? precise[next] : nil
            // A precise reading the same device took a moment before or after is where the photo was,
            // even outside the stated error (which is only the device's own estimate of it): the guess is
            // the stale or rough one. Unless the reading on the other side could not have reached it.
            func close(_ witness: Fix) -> Bool {
                !fix.camera.isEmpty && witness.camera == fix.camera && abs(witness.time.timeIntervalSince(fix.time)) <= coarseMomentSeconds
            }
            func reachable(_ one: Fix, _ other: Fix?) -> Bool {
                guard let other else { return true }
                return GeoMath.distance(one.coordinate, other.coordinate) <= roadMetersPerSecond * max(60, abs(other.time.timeIntervalSince(one.time)))
            }
            if before == nil, next > 0, close(precise[next - 1]), reachable(precise[next - 1], after) { before = precise[next - 1] }
            if after == nil, next < precise.count, close(precise[next]), reachable(precise[next], before) { after = precise[next] }
            var estimate: GeoCoordinate?
            var radius = 250.0
            if let before, let after {
                let span = after.time.timeIntervalSince(before.time)
                estimate = GeoMath.interpolate(before.coordinate, after.coordinate, fraction: span > 0 ? fix.time.timeIntervalSince(before.time) / span : 0)
                radius = max(radius, GeoMath.distance(before.coordinate, after.coordinate) / 2)
            } else if let only = before ?? after {
                // One reading on one side: the photo was taken on the way to or from it. Allow walking pace.
                estimate = only.coordinate
                radius = max(radius, abs(only.time.timeIntervalSince(fix.time)) * 1.4)
            }
            // Beside a precise reading the same device took a moment away, the photo stood no farther from it
            // than that moment allows: a place on the route, not a region.
            if estimate != nil, let nearest = [before, after].compactMap({ $0 }).filter(close)
                .min(by: { abs($0.time.timeIntervalSince(fix.time)) < abs($1.time.timeIntervalSince(fix.time)) }) {
                radius = min(radius, max(nearest.accuracyMeters ?? 0, abs(nearest.time.timeIntervalSince(fix.time)) * roadMetersPerSecond))
            }
            result.append(.init(id: fix.id, accuracyMeters: accuracy, estimate: estimate, radiusMeters: min(radius, accuracy),
                before: before?.id, after: after?.id))
        }
        return result
    }

    /// One device cannot leave a place and be back within minutes at motorway speed, nor go far aside
    /// and come back within a few minutes (`excursionSeconds`). A reading that jumps away from the same
    /// device's readings just before and just after it, while those two agree with each other or lie
    /// close compared to the way out and back, is a single bad reading. Only the device's own readings
    /// are compared: two people with two cameras may really be far apart.
    public struct Spike: Equatable, Sendable {
        public let id: UUID
        public let estimate: GeoCoordinate
        public let radiusMeters: Double
        public let before: UUID
        public let after: UUID
        public let offsetMeters: Double
        /// Which reading of the evidence found it: a jump no ground travel makes, or a short fast
        /// excursion that a car could make but nobody makes with a photo at the turn.
        public let kind: Kind

        public enum Kind: String, Codable, Sendable {
            /// Out and back faster than anything on the ground, the readings either side together.
            case jump
            /// Far aside and back within `excursionSeconds`, the readings either side close compared to
            /// the way out and back: possible to drive, not with a photo at the turn.
            case excursion
        }
    }

    static let spikeWindow: TimeInterval = 10 * 60
    static let spikeMeters = 300.0
    static let spikeMetersPerSecond = 33.0
    /// A short excursion: out and back within `excursionSeconds`, the way out and back at least
    /// `excursionRatio` times the way between the two readings around it (at least 100 m), and one of the
    /// two legs faster than anyone walks. Nobody goes far aside and comes back in a few minutes at that
    /// pace with a photo at the turn: the reading at the turn is a bad one. A longer stretch out and back is
    /// a real drive to somewhere and back, and a slower one a walk.
    static let excursionSeconds: TimeInterval = 5 * 60
    static let excursionRatio = 4.0
    static let excursionMetersPerSecond = 10.0

    public static func spikes(_ input: [Fix]) -> [Spike] { spikes(input, frozen: Set(staleFixes(input).map(\.id))) }

    /// `spikes`, with the ids of `staleFixes(input)` given.
    static func spikes(_ input: [Fix], frozen: Set<UUID>) -> [Spike] {
        jumpGroups(input, frozen: frozen).flatMap { spikes(ofOneCamera: $0) }
    }

    /// The readings the jumps and the late readings are looked for among (neither repeated old readings
    /// nor rough guesses), by camera: each camera's readings are compared with its own alone.
    static func jumpGroups(_ input: [Fix], frozen: Set<UUID>) -> [[Fix]] {
        let excluded = frozen.union(input.filter { ($0.accuracyMeters ?? 0) > coarseAccuracyMeters }.map(\.id))
        return Array(Dictionary(grouping: input.filter { !excluded.contains($0.id) }, by: \.camera).values)
    }

    /// `spikes` among one camera's readings of `jumpGroups`.
    static func spikes(ofOneCamera own: [Fix]) -> [Spike] {
        var result: [Spike] = []
        let fixes = own.sorted { $0.time == $1.time ? $0.id.uuidString < $1.id.uuidString : $0.time < $1.time }
        guard fixes.count >= 3 else { return [] }
        for index in 1..<(fixes.count - 1) {
            let before = fixes[index - 1], fix = fixes[index], after = fixes[index + 1]
            let lead = fix.time.timeIntervalSince(before.time), tail = after.time.timeIntervalSince(fix.time)
            guard lead > 0, tail > 0, lead <= spikeWindow, tail <= spikeWindow else { continue }
            let out = GeoMath.distance(before.coordinate, fix.coordinate), back = GeoMath.distance(fix.coordinate, after.coordinate)
            let across = GeoMath.distance(before.coordinate, after.coordinate)
            let jump = across <= 0.3 * min(out, back) && out / lead >= spikeMetersPerSecond && back / tail >= spikeMetersPerSecond
            // The lower bar of an excursion holds only within one named device: readings without a
            // device name may be several devices' (`photoDevices` and `heldFixes` refuse them too).
            let excursion = !fix.camera.isEmpty && lead + tail <= excursionSeconds && (out + back) / max(across, 100) >= excursionRatio
                && max(out / lead, back / tail) >= excursionMetersPerSecond
            guard out >= spikeMeters, back >= spikeMeters, jump || excursion,
                  let estimate = GeoMath.interpolate(before.coordinate, after.coordinate, fraction: lead / (lead + tail)) else { continue }
            result.append(.init(id: fix.id, estimate: estimate, radiusMeters: max(100, across / 2), before: before.id, after: after.id,
                offsetMeters: GeoMath.distance(fix.coordinate, estimate), kind: jump ? .jump : .excursion))
        }
        return result
    }

    /// A device that did not refresh its position stamps photos with a place it had already left: after
    /// being put away (its first photo after the pause), or between its slow updates while travelling.
    /// Seen alone each such photo looks located; next to the same device's next reading it is impossible,
    /// farther than anything on the ground goes in the time between. A late position is always one from
    /// the past, never from the future, so the readings that cannot reach the next one are set aside when
    /// - they stay at one place (they were not refreshed) that the journey had reached in time,
    /// - the last reading before them reaches the far reading at a road's pace (the journey had time), and
    /// - the journey goes on from the far reading on the ground, and the device does not come back to the
    ///   held place within hours (then the far reading, or another person's phone of the same model, is the odd one), and
    /// - the far reading is not so far that the jump may be a flight: a phone in a cabin keeps the departure's place.
    /// Each is placed between that last reading and the far one, at its moment.
    public struct HeldFix: Equatable, Sendable {
        public let id: UUID
        public let estimate: GeoCoordinate
        public let radiusMeters: Double
        /// The last reading of the same device that reaches the far reading, and the far reading.
        public let before: UUID
        public let after: UUID
        public let offsetMeters: Double
    }

    /// A step faster than this is not travel on the ground: the fastest train keeps up less.
    static let unrefreshedMetersPerSecond = 100.0
    /// A road's pace: the journey had time to cover a step at this speed or less.
    static let roadMetersPerSecond = 40.0
    static let heldLookback: TimeInterval = 3 * 3600
    static let heldReturnWindow: TimeInterval = 60 * 60
    /// A jump this long may be a flight and is left alone.
    static let heldFarthestMeters = TaxiHops.shortestFlightMeters

    public static func heldFixes(_ input: [Fix]) -> [HeldFix] {
        let frozen = Set(staleFixes(input).map(\.id))
        return heldFixes(input, frozen: frozen, jumps: Set(spikes(input, frozen: frozen).map(\.id)))
    }

    /// `heldFixes`, with the ids of `staleFixes(input)` and of `spikes(input)` given.
    static func heldFixes(_ input: [Fix], frozen: Set<UUID>, jumps: Set<UUID>) -> [HeldFix] {
        jumpGroups(input, frozen: frozen).flatMap { heldFixes(ofOneCamera: $0, jumps: jumps) }
    }

    /// `heldFixes` among one camera's readings of `jumpGroups`; `jumps` need hold that camera's alone.
    static func heldFixes(ofOneCamera group: [Fix], jumps: Set<UUID>) -> [HeldFix] {
        var result: [HeldFix] = []
        // A reading of no place, or of an unnamed device, says nothing about one device's journey.
        let own = group.filter { !$0.coordinate.isNullIsland && !$0.camera.isEmpty }
        func reaches(_ a: Fix, _ b: Fix, at speed: Double) -> Bool {
            GeoMath.distance(a.coordinate, b.coordinate) <= speed * max(1, b.time.timeIntervalSince(a.time))
        }
        let fixes = own.sorted { $0.time == $1.time ? $0.id.uuidString < $1.id.uuidString : $0.time < $1.time }
        var held = Set<UUID>()
        for index in fixes.indices.dropFirst() where index + 1 < fixes.count {
            let far = fixes[index], last = fixes[index - 1]
            // Readings of one moment that disagree are a conflict, not a late reading: that one is earlier.
            guard !held.contains(last.id), !jumps.contains(far.id), far.time > last.time, far.time.timeIntervalSince(last.time) <= spikeWindow,
                  GeoMath.distance(last.coordinate, far.coordinate) >= spikeMeters,
                  GeoMath.distance(last.coordinate, far.coordinate) < heldFarthestMeters,
                  !reaches(last, far, at: unrefreshedMetersPerSecond) else { continue }
            // Back to the last reading that reaches the far one at a road's pace.
            var anchor = index - 1
            while anchor >= 0, !reaches(fixes[anchor], far, at: roadMetersPerSecond),
                  far.time.timeIntervalSince(fixes[anchor].time) <= heldLookback { anchor -= 1 }
            guard anchor >= 0, far.time.timeIntervalSince(fixes[anchor].time) <= heldLookback,
                  reaches(fixes[anchor], far, at: roadMetersPerSecond) else { continue }
            let from = fixes[anchor], stale = Array(fixes[(anchor + 1)..<index]), next = fixes[index + 1]
            let across = GeoMath.distance(from.coordinate, far.coordinate)
            let span = far.time.timeIntervalSince(from.time)
            guard span > 0, !stale.isEmpty, !stale.contains(where: { held.contains($0.id) }),
                  // Not refreshed: one place, which the journey had reached from the last reading in time.
                  stale.allSatisfy({ x in stale.allSatisfy { GeoMath.distance(x.coordinate, $0.coordinate) <= spikeMeters } }),
                  stale.allSatisfy({ reaches(from, $0, at: roadMetersPerSecond) }),
                  // The journey goes on from the far reading, on the ground, and does not come back.
                  next.time.timeIntervalSince(far.time) <= heldReturnWindow,
                  // On the ground: a take-off or landing jumps on from step to step.
                  zip(fixes[index...].prefix(4), fixes[(index + 1)...].prefix(3)).allSatisfy({ reaches($0, $1, at: unrefreshedMetersPerSecond) }),
                  GeoMath.distance(next.coordinate, far.coordinate) < GeoMath.distance(next.coordinate, last.coordinate),
                  !fixes[(index + 1)...].prefix(while: { $0.time.timeIntervalSince(far.time) <= heldLookback })
                      .contains(where: { GeoMath.distance($0.coordinate, last.coordinate) < spikeMeters }) else { continue }
            for photo in stale {
                let fraction = min(1, max(0, photo.time.timeIntervalSince(from.time) / span))
                guard let estimate = GeoMath.interpolate(from.coordinate, far.coordinate, fraction: fraction) else { continue }
                held.insert(photo.id)
                let radius = max(100, min(across / 2, far.time.timeIntervalSince(photo.time) * spikeMetersPerSecond))
                result.append(.init(id: photo.id, estimate: estimate, radiusMeters: radius, before: from.id, after: far.id,
                    offsetMeters: GeoMath.distance(photo.coordinate, estimate)))
            }
        }
        return result
    }

    /// Readings the device wrote without a fresh position, among `kept` (the readings no other rule set
    /// aside), each placed between the good readings around it. Read on the map only (`mapFindings`):
    /// the route's stored evidence is made without it, so no saved analysis changes.
    ///
    /// A device that wrote a place it had already left again, its own exact coordinate from earlier with
    /// other places in between, at a step from the reading beside it that no road covers in the time
    /// between (`revisitedFixes`). An exact repeat alone proves nothing: positions in whole arc-seconds
    /// repeat honestly, so the step must be impossible too, and the reading beside it must be a fresh
    /// place the journey reached on the ground.
    ///
    /// And a reading that still holds a place the journey left by air: no aircraft reaches the trip's
    /// next reading from it in the time between (`lateFlightFixes`).
    public static func unrefreshedFixes(_ kept: [Fix]) -> [HeldFix] {
        let revisited = revisitedFixes(kept)
        let moved = Set(revisited.map(\.id))
        return revisited + lateFlightFixes(kept.filter { !moved.contains($0.id) })
    }

    /// How long before the far reading a flight's departure reading may be.
    static let flightLookback: TimeInterval = 24 * 3600

    /// A phone in a cabin keeps the departure's place, or one near it, for hours after take-off. Every
    /// device's readings are read together in time order: a reading from which no aircraft reaches the
    /// trip's next reading, a flight's length away, in the time between, is set aside with the readings
    /// before it back to the departure (the last reading from which an aircraft does reach it) when
    /// - those readings stand at one place, which an aircraft reaches from the departure in time;
    /// - departure and far reading make a flight (`TaxiHops.isFlight`);
    /// - the journey goes on from the far reading: the reading after it follows it, and nothing comes back
    ///   to the held place within `heldLookback`; and the far reading's device had not written its place before;
    /// - the held reading's own device goes on too: its next reading is nearer the far reading than the
    ///   held place (another person's phone that stayed would come back to it).
    /// Each is placed between the departure and the far reading at its moment; the map puts a photo taken
    /// in the air on the flight line (`timePlacements`).
    static func lateFlightFixes(_ kept: [Fix]) -> [HeldFix] {
        let fixes = kept.filter { !$0.coordinate.isNullIsland }
            .sorted { $0.time == $1.time ? $0.id.uuidString < $1.id.uuidString : $0.time < $1.time }
        guard fixes.count >= 4 else { return [] }
        func meters(_ a: Fix, _ b: Fix) -> Double { GeoMath.distance(a.coordinate, b.coordinate) }
        func flies(_ a: Fix, _ b: Fix) -> Bool { meters(a, b) <= aircraftMetersPerSecond * max(1, fixSeconds(a, b)) }
        // Whether a reading's device had written its exact place before it.
        var seen = Set<String>(), repeated = Set<UUID>()
        for fix in fixes {
            let key = "\(fix.camera)|\(fix.coordinate.latitude)|\(fix.coordinate.longitude)"
            if !seen.insert(key).inserted { repeated.insert(fix.id) }
        }
        var result: [HeldFix] = [], held = Set<UUID>()
        for index in fixes.indices.dropFirst() where index + 2 < fixes.count {
            let late = fixes[index], far = fixes[index + 1], next = fixes[index + 2]
            guard !late.camera.isEmpty, !held.contains(late.id), meters(late, far) >= TaxiHops.shortestFlightMeters, !flies(late, far),
                  !repeated.contains(far.id) else { continue }
            var anchor = index - 1
            while anchor >= 0, !flies(fixes[anchor], far), far.time.timeIntervalSince(fixes[anchor].time) <= flightLookback { anchor -= 1 }
            guard anchor >= 0, flies(fixes[anchor], far), far.time.timeIntervalSince(fixes[anchor].time) <= flightLookback else { continue }
            let from = fixes[anchor], stale = Array(fixes[(anchor + 1)...index])
            guard TaxiHops.isFlight(from: .init(time: from.time, coordinate: from.coordinate), to: .init(time: far.time, coordinate: far.coordinate)),
                  stale.allSatisfy({ x in !held.contains(x.id) && flies(from, x) && stale.allSatisfy { meters(x, $0) <= spikeMeters } }),
                  // The journey goes on from the far reading and does not come back.
                  flies(far, next), meters(next, far) < meters(next, late),
                  !fixes[(index + 1)...].prefix(while: { $0.time.timeIntervalSince(far.time) <= heldLookback })
                      .contains(where: { meters($0, late) < spikeMeters }),
                  // The held reading's own device goes on with it.
                  let own = fixes[(index + 1)...].first(where: { $0.camera == late.camera }), meters(own, far) < meters(own, late) else { continue }
            let span = far.time.timeIntervalSince(from.time), across = meters(from, far)
            for fix in stale {
                let fraction = span > 0 ? min(1, max(0, fix.time.timeIntervalSince(from.time) / span)) : 0
                guard let estimate = GeoMath.interpolate(from.coordinate, far.coordinate, fraction: fraction) else { continue }
                held.insert(fix.id)
                result.append(.init(id: fix.id, estimate: estimate,
                    radiusMeters: max(100, min(across / 2, far.time.timeIntervalSince(fix.time) * aircraftMetersPerSecond)),
                    before: from.id, after: far.id, offsetMeters: GeoMath.distance(fix.coordinate, estimate)))
            }
        }
        return result
    }

    /// How far apart two photos' lags behind their GPS time stamps may be for the stamps to be read as
    /// when their positions were taken; farther, the photos' own moments are used.
    static let fixTimeSlack: TimeInterval = 30 * 60

    /// The seconds between two readings: between the moments their positions were taken when both
    /// photos record one and lag behind it alike (a phone stamps a fix it reuses with its old time, or
    /// with a time just after the fix before it), else between the photos. Alike, not each close to its
    /// photo's moment: a camera whose clock was read in the wrong zone lags its stamps by the same hours.
    static func fixSeconds(_ a: Fix, _ b: Fix) -> TimeInterval {
        if let first = a.fixTime, let second = b.fixTime,
           abs(a.time.timeIntervalSince(first) - b.time.timeIntervalSince(second)) <= fixTimeSlack {
            return abs(second.timeIntervalSince(first))
        }
        return abs(b.time.timeIntervalSince(a.time))
    }

    /// The device's own exact coordinate from earlier, written again (`unrefreshedFixes`). Each named
    /// camera's readings are read alone, in runs of one exact coordinate. A run at a place the camera
    /// recorded before, with other places in between, is read against the runs either side: a reading
    /// of it that a road could not have reached from the reading just before the run, or left for the
    /// reading just after it, in the time between (`fixSeconds`), is set aside, when
    /// - that reading beside it is at a place the camera had not recorded before, reached on the ground
    ///   from the run on its other side (it is where the journey went on), and
    /// - the readings just before and just after the run agree, a road's pace apart.
    /// It is placed between those two, at its moment.
    static func revisitedFixes(_ kept: [Fix]) -> [HeldFix] {
        var result: [HeldFix] = []
        func reaches(_ a: Fix, _ b: Fix) -> Bool {
            GeoMath.distance(a.coordinate, b.coordinate) <= roadMetersPerSecond * max(1, fixSeconds(a, b))
        }
        let named = kept.filter { !$0.camera.isEmpty && !$0.coordinate.isNullIsland }
        for group in Dictionary(grouping: named, by: \.camera).values.sorted(by: { $0[0].camera < $1[0].camera }) {
            let fixes = group.sorted { $0.time == $1.time ? $0.id.uuidString < $1.id.uuidString : $0.time < $1.time }
            var runs: [Range<Int>] = []
            var first = 0
            for index in fixes.indices.dropFirst() where fixes[index].coordinate != fixes[first].coordinate {
                runs.append(first..<index); first = index
            }
            if !fixes.isEmpty { runs.append(first..<fixes.count) }
            guard runs.count >= 4 else { continue }
            var seen = Set<GeoCoordinate>(), revisit: [Bool] = []
            for run in runs {
                let coordinate = fixes[run.lowerBound].coordinate
                revisit.append(seen.contains(coordinate)); seen.insert(coordinate)
            }
            for k in runs.indices.dropFirst().dropLast() where revisit[k] {
                let previous = fixes[runs[k - 1].upperBound - 1], next = fixes[runs[k + 1].lowerBound]
                guard reaches(previous, next) else { continue }
                // The place beside the run is a fresh one the journey reached on the ground from its other side.
                let fromBefore = k >= 2 && !revisit[k - 1] && reaches(fixes[runs[k - 2].upperBound - 1], fixes[runs[k - 1].lowerBound])
                let toAfter = k + 2 < runs.count && !revisit[k + 1] && reaches(fixes[runs[k + 1].upperBound - 1], fixes[runs[k + 2].lowerBound])
                guard fromBefore || toAfter else { continue }
                let across = GeoMath.distance(previous.coordinate, next.coordinate)
                let span = next.time.timeIntervalSince(previous.time)
                for index in runs[k] {
                    let fix = fixes[index]
                    func impossible(_ a: Fix, _ b: Fix) -> Bool { GeoMath.distance(a.coordinate, b.coordinate) >= spikeMeters && !reaches(a, b) }
                    guard (fromBefore && impossible(previous, fix)) || (toAfter && impossible(fix, next)) else { continue }
                    let fraction = span > 0 ? min(1, max(0, fix.time.timeIntervalSince(previous.time) / span)) : 0
                    guard let estimate = GeoMath.interpolate(previous.coordinate, next.coordinate, fraction: fraction) else { continue }
                    result.append(.init(id: fix.id, estimate: estimate, radiusMeters: max(100, across / 2), before: previous.id, after: next.id,
                        offsetMeters: GeoMath.distance(fix.coordinate, estimate)))
                }
            }
        }
        return result
    }

    /// Every rule read for the map: the route's rules (`Reading`) and, among the readings they keep, the
    /// readings that were not refreshed (`unrefreshedFixes`), set aside with their estimates too. The
    /// route's stored evidence reads `Reading` alone.
    static func mapFindings(_ fixes: [Fix]) -> (aside: Set<UUID>, explained: [UUID: Correction]) {
        let reading = Reading(fixes)
        var aside = reading.setAside, explained = reading.explainedEstimates
        for held in unrefreshedFixes(fixes.filter { !aside.contains($0.id) }) where explained[held.id] == nil {
            aside.insert(held.id)
            explained[held.id] = .init(rule: .singleJump, coordinate: held.estimate, radiusMeters: held.radiusMeters, witnessIDs: [held.before, held.after])
        }
        return (aside, explained)
    }

    /// Where a photo with no position of its own was taken, from the trusted positions just before
    /// and after it. Between two readings that are close in time and place, the point at its moment;
    /// next to a single reading a few minutes away, that reading; between the two ends of a flight,
    /// the point on the flight line where the aircraft was at its moment, when it was taken while
    /// the aircraft was in the air (`airborne`). A photo taken at the hotel or the airport before
    /// or after a flight gets no estimate from it.

    public static func timeEstimates(unlocated: [(id: UUID, time: Date)], trusted: [Fix]) -> [UUID: GeoCoordinate] {
        timePlacements(unlocated: unlocated, trusted: trusted).mapValues(\.coordinate)
    }

    /// What the owner said about flying, as the map's links read it (`RecallConnectorBuilder.connectors`):
    /// a photo is placed in the air only on a hop the map draws as a flight.
    public struct FlightModes: Hashable, Sendable {
        /// False on a trip the owner says had no flight.
        public var infersFlights: Bool
        /// The days the owner says had no flight (`TripWorkspace.flightlessDays`).
        public var grounded: [DateInterval]
        /// Moves the owner saved as flights: a flight whatever their length or pace.
        public var flights: [DateInterval]
        /// Moves the owner saved as any other mode: no flight was in the air while one lasted.
        public var ground: [DateInterval]
        /// Photos taken in a cabin in flight: the scene the local model read, or an in-flight screen in them.
        public var cabin: Set<UUID> = []
        /// Photos whose scene the local model read as anywhere but a cabin in flight.
        public var seen: Set<UUID> = []
        /// The scene the local model read in each photo (`PhotoSceneContext.settings`): how the photos around a
        /// ticket's flight tell where the traveller was before it left, on board, and after it came down.
        public var scenes: [UUID: String] = [:]
        /// Places the text in photos without a position names (a station's or a sight's sign the recogniser read
        /// and the place store matched within reach, `LibrarySession.signPlacements`): each such photo stands
        /// there, and the photos taken around it are placed from it as from a reading.
        public var namedPlaces: [UUID: GeoCoordinate] = [:]
        /// The flights the trip's tickets name: a flight whose time one covers is two when it stops at the
        /// ticket's destination, and a pin the ticket's route rules out is no place on the way.
        public var tickets: [FlightTicketLeg] = []
        /// Landings an in-flight screen gives: the photo's moment and the time left to the destination it shows.
        public var landings: [Date] = []
        public init(infersFlights: Bool = true, grounded: [DateInterval] = [], flights: [DateInterval] = [], ground: [DateInterval] = []) {
            self.infersFlights = infersFlights; self.grounded = grounded; self.flights = flights; self.ground = ground
        }

        /// What the owner said in `workspace` and in the saved modes of its moves (`reviews`, the latest of each counts).
        public init(workspace: TripWorkspace, reviews: [TripReviewRevision]) {
            self.init(infersFlights: !workspace.unusedModes.contains(.flight), grounded: workspace.flightlessDays)
            guard let analysis = workspace.analysis else { return }
            let latest = Dictionary(reviews.filter { $0.analysisID == analysis.id }.map { ($0.candidateID, $0) }, uniquingKeysWith: { _, newer in newer })
            for movement in analysis.movements where movement.end > movement.start {
                guard let review = latest[movement.id], review.decision == .accepted else { continue }
                let span = DateInterval(start: movement.start, end: movement.end)
                // A 기타 move (a cable car, a horse…) is the owner saying it was no flight.
                if review.mode == .flight { flights.append(span) } else if review.mode != .unknown || RecallOtherMode.isOther(review) { ground.append(span) }
            }
        }

        /// Whether the hop between two readings may be a flight: one the owner saved as a flight, or
        /// a plausible one (`RecallConnectorBuilder.isPlausibleFlight`) on a trip and a day with flights,
        /// read by the day its middle falls in as the links are.
        func allowsFlight(from before: Fix, to after: Fix) -> Bool {
            if flights.contains(where: { $0.start < after.time && $0.end > before.time }) { return true }
            guard infersFlights, RecallConnectorBuilder.isPlausibleFlight(.init(time: before.time, coordinate: before.coordinate),
                                                                          .init(time: after.time, coordinate: after.coordinate)) else { return false }
            let middle = before.time.addingTimeInterval(after.time.timeIntervalSince(before.time) / 2)
            return !grounded.contains { $0.start <= middle && middle < $0.end }
        }
        /// Whether a move the owner saved as another mode lasted while the aircraft would have been in the air.
        func isGround(_ airborne: DateInterval) -> Bool {
            ground.contains { $0.start < airborne.end && $0.end > airborne.start }
        }
    }

    /// The photos a flight between two readings is looked for among (`airborne`): every photo of the
    /// traveller's own devices, located or not, but those from somewhere the traveller was not, each
    /// with the zone its clock showed (`Clock`); and the times of the places the owner pinned.
    struct FlightContext {
        struct Stamp {
            let time: Date; let camera: String; let clock: Int?
            /// Seen in a cabin in flight (true), anywhere else (false), or not seen (nil).
            var cabin: Bool? = nil
        }
        /// In time order.
        var stamps: [Stamp] = []
        /// The devices whose photos without a position may be put in the air: those that recorded a
        /// reading the trip keeps. A photo received from someone who was not on board is not.
        var aboard: Set<String>?
        /// The device that took each photo.
        var cameras: [UUID: String] = [:]
        /// The zone each reading's clock showed, by reading.
        var clocks: [UUID: Int] = [:]
        /// The places the owner pinned a photo at, at the photo's moment. A pin the traveller could have
        /// reached from the readings around it is one more place along the way (`timePlacements`); one
        /// nobody could have gone to in time says where the traveller was, so no flight is read across it.
        var pins: [Fix] = []
        var modes = FlightModes()
    }

    /// The offset in seconds east of UTC that a photo's clock showed: its recorded wall time less the
    /// moment it was taken, to the nearest quarter hour a zone uses. Nil when the two are not a zone
    /// apart (a time the owner stated, a clock set wrong by minutes).
    static func clockOffset(wall text: String?, time: Date) -> Int? {
        guard let text, let wall = civilSeconds(text) else { return nil }
        let offset = wall - time.timeIntervalSince1970
        let quarter = (offset / 900).rounded() * 900
        guard abs(offset - quarter) <= 90, abs(quarter) <= 14 * 3600 else { return nil }
        return Int(quarter)
    }

    /// The moment a GPS time stamp in EXIF form ("yyyy:MM:dd HH:mm:ss", UTC) names; nil when unreadable.
    static func gpsTime(_ text: String?) -> Date? {
        guard let text, !text.isEmpty, let seconds = civilSeconds(text) else { return nil }
        return Date(timeIntervalSince1970: seconds)
    }

    /// Seconds since 1970 of an EXIF civil time read as if it were UTC.
    private static func civilSeconds(_ text: String) -> Double? {
        guard PhotoMetadata.captureDay(text) != nil else { return nil }
        let bytes = Array(text.utf8.prefix(19))
        func number(_ range: Range<Int>) -> Int { range.reduce(0) { $0 * 10 + Int(bytes[$1] - 48) } }
        // Days from the civil date (proleptic Gregorian), so no formatter or zone is needed.
        var year = number(0..<4)
        let month = number(5..<7), day = number(8..<10)
        year -= month <= 2 ? 1 : 0
        let era = (year >= 0 ? year : year - 399) / 400, yearOfEra = year - era * 400
        let dayOfYear = (153 * (month + (month > 2 ? -3 : 9)) + 2) / 5 + day - 1
        let days = era * 146_097 + yearOfEra * 365 + yearOfEra / 4 - yearOfEra / 100 + dayOfYear - 719_468
        return Double(days * 86_400 + number(11..<13) * 3600 + number(14..<16) * 60 + number(17..<19))
    }

    /// `timeEstimates`, each with the readings it was made from. A photo in `aside` is a reading set
    /// aside: it is placed only when it was taken in the air, at the same point of the flight as a
    /// photo without a position taken at its moment.
    static func timePlacements(unlocated: [(id: UUID, time: Date)], trusted: [Fix], aside: [(id: UUID, time: Date)] = [],
                               context: FlightContext? = nil, width: Int = RoutingTuning.workers) -> [UUID: Placement] {
        let fixes = trusted.sorted { $0.time < $1.time }
        guard !fixes.isEmpty else { return [:] }
        let stamps = context?.stamps ?? unlocated.map { FlightContext.Stamp(time: $0.time, camera: "", clock: nil) }.sorted { $0.time < $1.time }
        let times = stamps.map(\.time)
        let modes = context?.modes ?? FlightModes()
        func lowerBound(_ values: [Date], _ isAfter: (Date) -> Bool) -> Int {
            var low = 0, high = values.count
            while low < high { let mid = (low + high) / 2; if isAfter(values[mid]) { high = mid } else { low = mid + 1 } }
            return low
        }
        let fixTimes = fixes.map(\.time)
        // The places a flight is read between: the readings, and the owner's pins among them that the
        // aircraft could have flown to and from. A layover the owner pinned splits one long flight in two
        // there; a pin no aircraft could have reached in time is no place on the way, and a flight is
        // read across none.
        var legs = fixes
        var impossible: [Date] = []
        for pin in (context?.pins ?? []).sorted(by: { $0.time < $1.time }) {
            // A pin the traveller's ticket proves was not where they were at the time stays where it is, and
            // is no place the aircraft flew to or from.
            if FlightTicketLeg.contradicted(modes.tickets, at: pin.coordinate, time: pin.time) { continue }
            let next = lowerBound(fixTimes) { $0 >= pin.time }
            let reachable = [next > 0 ? fixes[next - 1] : nil, next < fixes.count ? fixes[next] : nil].allSatisfy { reading in
                guard let reading else { return true }
                return GeoMath.distance(reading.coordinate, pin.coordinate)
                    <= abs(reading.time.timeIntervalSince(pin.time)) * aircraftMetersPerSecond + pinSlackMeters
            }
            if reachable { legs.append(pin) } else { impossible.append(pin.time) }
        }
        legs.sort { $0.time < $1.time }
        // A flight a ticket says stopped short of where the readings end it is two: the ticket's origin when it
        // left, the destination when it came down and when it left again. The photos taken in the air stand
        // on the line of the leg they were taken on; the pins at the stopover stay where the owner put them.
        if modes.infersFlights {
            for ticket in modes.tickets {
                guard let index = legs.indices.dropFirst().first(where: { legs[$0 - 1].time <= ticket.departure && ticket.departure < legs[$0].time }),
                      ticket.isStopover(from: legs[index - 1].coordinate, to: legs[index].coordinate),
                      !ticket.contradicts(at: legs[index].coordinate, time: legs[index].time),
                      let stop = ticket.stopover(reaching: legs[index].coordinate, at: legs[index].time) else { continue }
                var added = [Fix(id: ticket.readingID(0), time: ticket.departure, coordinate: ticket.origin, camera: ""),
                             Fix(id: ticket.readingID(1), time: stop.landed, coordinate: ticket.destination, camera: "")]
                if stop.left > stop.landed { added.append(Fix(id: ticket.readingID(2), time: stop.left, coordinate: ticket.destination, camera: "")) }
                legs.insert(contentsOf: added, at: index)
            }
        }
        let legTimes = legs.map(\.time)
        func isFlight(_ index: Int) -> Bool { index > 0 && index < legs.count && modes.allowsFlight(from: legs[index - 1], to: legs[index]) }
        // A reading taken in the cabin between two flights with no time on the ground between them
        // (`RecallConnector.dayPieces`): the aircraft was in the air there, so no taxiing at it.
        func inCabin(_ reading: Int) -> Bool {
            guard isFlight(reading), isFlight(reading + 1) else { return false }
            let first = legs[reading - 1], middle = legs[reading], last = legs[reading + 1]
            let cruise = (GeoMath.distance(first.coordinate, middle.coordinate) + GeoMath.distance(middle.coordinate, last.coordinate))
                / RecallConnector.cruiseMetersPerSecond
            return last.time.timeIntervalSince(first.time) - cruise < RecallConnector.stopoverSeconds
        }
        // When the aircraft was in the air on the flight that ends at each reading, worked out once.
        var flights: [Int: DateInterval?] = [:]
        func flight(arrivingAt index: Int) -> DateInterval? {
            if let known = flights[index] { return known }
            let before = legs[index - 1], after = legs[index]
            var airborne: DateInterval?
            // A pin nobody could have reached between the readings says where the traveller was: no flight across it.
            let pinned = lowerBound(impossible) { $0 > before.time } < lowerBound(impossible) { $0 >= after.time }
            if isFlight(index), !pinned {
                let first = lowerBound(times) { $0 > before.time }, last = lowerBound(times) { $0 >= after.time }
                let inside = stamps[first..<max(first, last)]
                // The zones the clock of the readings' device showed at each end, and its photos between.
                var clock: Clock?
                if before.camera == after.camera, let departure = context?.clocks[before.id], let arrival = context?.clocks[after.id], departure != arrival {
                    clock = Clock(departure: departure, arrival: arrival,
                        photos: inside.filter { $0.camera == before.camera }.compactMap { stamp in stamp.clock.map { (stamp.time, $0) } })
                }
                // Photos seen in a cabin in flight, on the departure's clock where it is known, and a landing an in-flight screen gives.
                let cabin = inside.filter { $0.cabin == true && (clock == nil || $0.camera != before.camera || $0.clock != clock?.arrival) }.map(\.time)
                let ground = inside.filter { $0.cabin == false }.map(\.time)
                let landings = modes.landings.filter { $0 > before.time && $0 <= after.time }
                airborne = Self.airborne(from: before.time, to: after.time, meters: GeoMath.distance(before.coordinate, after.coordinate),
                    photoTimes: inside.map(\.time)[...], taxiing: (!inCabin(index - 1), !inCabin(index)), clock: clock, cabin: cabin, ground: ground, landings: landings)
                if let interval = airborne, modes.isGround(interval) { airborne = nil }
            }
            flights[index] = .some(airborne)
            return airborne
        }
        func inTheAir(_ time: Date, _ low: Int) -> Placement? {
            guard low > 0, low < legs.count, let airborne = flight(arrivingAt: low), airborne.contains(time) else { return nil }
            let before = legs[low - 1], after = legs[low]
            // On the flight line, where the aircraft was at that moment.
            let fraction = airborne.duration > 0 ? min(1, max(0, time.timeIntervalSince(airborne.start) / airborne.duration)) : 0
            return GeoMath.interpolate(before.coordinate, after.coordinate, fraction: fraction)
                .map { Placement(coordinate: $0, from: .init(before), to: .init(after), fraction: fraction, onFlightPath: true) }
        }
        var result: [UUID: Placement] = [:]
        // The witness on one side of a photo: of the readings within `witnessSeconds`, the one whose own
        // error plus the walk since (or until) it is least, so a sharp fix a minute away is taken over a
        // reading at the very moment that is off by most of a kilometre.
        func witness(_ indices: StrideTo<Int>, of time: Date) -> Fix? {
            var best: (fix: Fix, score: Double)?
            for index in indices {
                let fix = fixes[index], seconds = abs(fix.time.timeIntervalSince(time))
                guard best == nil || seconds <= Self.witnessSeconds else { break }
                let score = (fix.accuracyMeters ?? Self.unstatedAccuracyMeters) + seconds * Self.walkingMetersPerSecond
                if best.map({ score < $0.score }) ?? true { best = (fix, score) }
            }
            return best?.fix
        }
        // What the readings either side of each photo say stands alone: worked out in runs of photos side
        // by side. Whether it was taken in the air reads the flights, worked out once as the photos are
        // gone through in order, as before.
        enum Outcome { case placed(Placement?), skipped, inTheAir }
        func outcome(_ photo: (id: UUID, time: Date)) -> Outcome {
            let low = lowerBound(fixTimes) { $0 >= photo.time }
            let before = witness(stride(from: low - 1, to: -1, by: -1), of: photo.time), after = witness(stride(from: low, to: fixes.count, by: 1), of: photo.time)
            let lead = before.map { photo.time.timeIntervalSince($0.time) }, tail = after.map { $0.time.timeIntervalSince(photo.time) }
            let apart = before.flatMap { b in after.map { GeoMath.distance(b.coordinate, $0.coordinate) } }
            // Close in time and place, or the same spot for hours: a museum, a meal, a hotel room.
            if let before, let after, let lead, let tail, let apart,
               (lead <= 30 * 60 && tail <= 30 * 60 && apart <= 3_000) || (lead <= 3 * 3600 && tail <= 3 * 3600 && apart <= 300) {
                let fraction = lead + tail > 0 ? lead / (lead + tail) : 0
                return .placed(GeoMath.interpolate(before.coordinate, after.coordinate, fraction: fraction)
                    .map { Placement(coordinate: $0, from: .init(before), to: .init(after), fraction: fraction) })
            } else if let nearest = [(before, lead), (after, tail)].compactMap({ pair in pair.0.flatMap { fix in pair.1.map { (fix, $0) } } })
                        .min(by: { $0.1 < $1.1 }), nearest.1 <= 5 * 60 {
                return .placed(Placement(coordinate: nearest.0.coordinate, from: .init(nearest.0), to: nil, fraction: 0))
            } else if let context, let aboard = context.aboard, !aboard.contains(context.cameras[photo.id] ?? "") {
                return .skipped
            }
            return .inTheAir
        }
        // One run of 256 photos or fewer is worked out on the calling thread.
        let part = max(256, unlocated.count / (max(1, width) * 4) + 1)
        let outcomes = ParallelWork.mapInOrder(Array(stride(from: 0, to: unlocated.count, by: part)), width: width) { first in
            unlocated[first..<min(first + part, unlocated.count)].map(outcome)
        }.flatMap { $0 }
        for (photo, found) in zip(unlocated, outcomes) {
            switch found {
            case .placed(let placement): result[photo.id] = placement
            case .skipped: continue
            case .inTheAir: if let placed = inTheAir(photo.time, lowerBound(legTimes) { $0 >= photo.time }) { result[photo.id] = placed }
            }
        }
        // A set-aside reading taken in the air stands where a photo without a position taken then does.
        for reading in aside {
            if let placed = inTheAir(reading.time, lowerBound(legTimes) { $0 >= reading.time }) { result[reading.id] = placed }
        }
        return result
    }

    /// How far from a photo without a position a sharper reading may be taken over the nearest one.
    static let witnessSeconds = 5 * 60.0
    /// A walk's pace, for how far the traveller may have gone between a reading and the photo.
    static let walkingMetersPerSecond = 1.4
    /// The error taken for a reading that states none (a camera's own receiver).
    static let unstatedAccuracyMeters = 50.0

    /// An airliner's average speed over the ground from take-off to touch-down, climb and descent
    /// included. Long-haul flights average about 205 m/s against the jet stream and 245 m/s with it;
    /// this is between the two.
    static let flightMetersPerSecond = 230.0
    /// The least time between a reading on the ground at an airport and the wheels leaving or touching
    /// the runway: pushing back and taxiing out, or taxiing in and leaving the aircraft.
    static let taxiSeconds = 20 * 60.0
    /// The slowest an airliner averages from take-off to touch-down, against the strongest jet streams:
    /// photos seen in a cabin longer before landing than this were taken at the gate.
    static let slowestFlightMetersPerSecond = 190.0
    /// Most flights average between these from take-off to touch-down.
    static let usualSlowestMetersPerSecond = 200.0, usualFastestMetersPerSecond = 250.0
    /// How long before the first photo seen in a cabin in flight the aircraft may have left the ground.
    static let boardedSeconds = 10 * 60.0

    /// What the clock of the device that took the readings at both ends of a flight showed: a phone
    /// keeps the departure's zone in the air and takes the arrival's from the network once it lands.
    struct Clock {
        /// Seconds east of UTC at the departure reading and at the arrival one.
        let departure: Int
        let arrival: Int
        /// That device's photos between the readings, in time order, with the zone each showed.
        let photos: [(time: Date, offset: Int)]
    }

    /// When the aircraft was in the air on a flight between two readings: as long as the flight takes
    /// at `flightMetersPerSecond`, or less when the readings leave less time than that and taxiing at
    /// the ends that are on the ground (down to an airliner's fastest, then all the time between them).
    ///
    /// Where in the time between the readings: the photos say. A device whose clock shows the arrival's
    /// zone had landed, so the aircraft was down by the first such photo; one still on the departure's
    /// zone was on board or had not left, so it was not down before the last such photo. Within that,
    /// the last stretch without photos long enough for the whole flight, the flight in its middle, so
    /// the photos either side of it were taken on the ground; without one, all the time between the
    /// readings when it is less than a stopover longer than the flight, the photos in it then taken on
    /// board. Without either, cabin photos split the photo-free time: when the clock changed zone, the
    /// aircraft landed between the last photo on the departure's clock and the first on the arrival's,
    /// and the photos taken during the flight before it were taken on board.
    /// `nil` when the photos leave no room: hours of them on both sides, and nothing that says which of
    /// them were taken on board.
    /// - Parameter photoTimes: capture times of the traveller's photos between the readings, in time order.
    /// - Parameter taxiing: whether the departure and the arrival reading were taken on the ground
    ///   (not in the cabin between two flights), so taxiing lies between it and the flight.
    static func airborne(from before: Date, to after: Date, meters: Double, photoTimes: ArraySlice<Date>,
                         taxiing: (departure: Bool, arrival: Bool) = (true, true), clock: Clock? = nil,
                         cabin: [Date] = [], ground: [Date] = [], landings: [Date] = []) -> DateInterval? {
        let found = airborne(from: before, to: after, meters: meters, photoTimes: photoTimes, taxiing: taxiing, clock: clock)
        let screens = landings.filter { $0 > before && $0 <= after }
        guard taxiing == (true, true), !cabin.isEmpty || !screens.isEmpty else { return found }
        // Photos seen in a cabin in flight were taken in the air, those seen anywhere else on the ground,
        // and an in-flight screen's time left says when it landed. The flight is the take-off and the
        // landing that leave the fewest photos where their scene says they were not: one seen anywhere
        // but a cabin in the air; one seen in a cabin after landing (the model calls far more photos a
        // cabin than are, so it counts for less), or before take-off (a cabin at the gate, for less
        // still); a landing an in-flight screen gives missed by more than its minutes; and a flight
        // longer or shorter than airliners take, by the hour. Of flights as good, the one nearest the
        // usual flight, then the one that ends later. The clock of the readings' device bounds the
        // landing as the clock rule read it (`DeviceClockZones`): not before its last photo on the
        // departure's zone, not after its first on the arrival's.
        let longest = meters / slowestFlightMetersPerSecond, shortest = meters / aircraftMetersPerSecond
        let flight = min(after.timeIntervalSince(before), max(shortest, meters / flightMetersPerSecond))
        let usual = (meters / usualFastestMetersPerSecond)...(meters / usualSlowestMetersPerSecond)
        let aboard = cabin.filter { $0 > before && $0 < after }.sorted(), seen = ground.filter { $0 > before && $0 < after }.sorted()
        var lowest = before.addingTimeInterval(shortest), highest = after
        if let clock {
            if let landed = clock.photos.first(where: { $0.offset == clock.arrival })?.time { highest = min(highest, landed) }
            if let held = clock.photos.last(where: { $0.offset == clock.departure && $0.time < highest })?.time { lowest = max(lowest, held) }
        }
        guard lowest <= highest else { return found }
        func count(_ values: [Date], from start: Date, to end: Date) -> Int {
            func bound(_ time: Date) -> Int {
                var low = 0, high = values.count
                while low < high { let mid = (low + high) / 2; if values[mid] < time { low = mid + 1 } else { high = mid } }
                return low
            }
            return max(0, bound(end) - bound(start))
        }
        var ends = screens + aboard.flatMap { [$0.addingTimeInterval(1), $0.addingTimeInterval(taxiSeconds)] }
            + seen.map { $0.addingTimeInterval(-1) } + [lowest, highest]
        if let found { ends.append(found.end) }
        if clock != nil, lowest > before.addingTimeInterval(shortest), highest > lowest {
            ends.append(lowest.addingTimeInterval(highest.timeIntervalSince(lowest) / 2))
        }
        var starts = aboard.flatMap { [$0, $0.addingTimeInterval(-boardedSeconds)] } + seen.map { $0.addingTimeInterval(1) }
        if let found { starts.append(found.start) }
        var best: (cost: Double, distance: Double, end: Date, start: Date)?
        for candidate in Set(ends) {
            let end = min(max(candidate, lowest), highest)
            let earliest = max(before, end.addingTimeInterval(-longest)), latest = end.addingTimeInterval(-shortest)
            guard earliest <= latest else { continue }
            let late = count(aboard, from: end, to: .distantFuture)
            // A screen's landing missed by more than its minutes counts as two scenes; within them, a little.
            let tolerance = DeviceClockZones.screenLandingTolerance
            let missed = screens.reduce(0.0) { sum, landing in
                let apart = abs(landing.timeIntervalSince(end))
                return sum + (apart > tolerance ? screenLandingCost : 0.1 * apart / tolerance)
            }
            for moment in starts + [end.addingTimeInterval(-flight)] {
                let start = min(max(moment, earliest), latest)
                let duration = end.timeIntervalSince(start)
                var cost = DeviceClockZones.groundInAirCost * Double(count(seen, from: start, to: end))
                    + DeviceClockZones.cabinAfterLandingCost * Double(late)
                    + DeviceClockZones.cabinBeforeTakeoffCost * Double(count(aboard, from: .distantPast, to: start)) + missed
                if duration < usual.lowerBound { cost += (usual.lowerBound - duration) / 7_200 }
                if duration > usual.upperBound { cost += (duration - usual.upperBound) / 7_200 }
                let distance = abs(duration - flight)
                if let current = best {
                    if cost > current.cost + 1e-9 { continue }
                    if abs(cost - current.cost) <= 1e-9 {
                        if distance > current.distance + 1e-6 { continue }
                        if abs(distance - current.distance) <= 1e-6, end <= current.end { continue }
                    }
                }
                best = (cost, distance, end, start)
            }
        }
        guard let best, best.end > best.start else { return found }
        return DateInterval(start: best.start, end: best.end)
    }

    /// What missing the landing an in-flight screen's time left gives costs: two photos' scenes.
    static let screenLandingCost = 2.0

    static func airborne(from before: Date, to after: Date, meters: Double, photoTimes: ArraySlice<Date>,
                         taxiing: (departure: Bool, arrival: Bool), clock: Clock?) -> DateInterval? {
        let window = after.timeIntervalSince(before)
        guard window > 0, meters > 0 else { return nil }
        let taxi = (taxiing.departure ? taxiSeconds : 0) + (taxiing.arrival ? taxiSeconds : 0)
        let flight = min(window, max(meters / aircraftMetersPerSecond, min(meters / flightMetersPerSecond, window - taxi)))
        // A reading in the cabin was taken in the air: the flight runs on from it, or up to it.
        switch taxiing {
        case (false, false): return DateInterval(start: before, end: after)
        case (false, true): return DateInterval(start: before, duration: flight)
        case (true, false): return DateInterval(start: after.addingTimeInterval(-flight), duration: flight)
        case (true, true): break
        }
        // What the clock says: down by the first photo on the arrival's zone, not before the last on the departure's.
        let soonest = before.addingTimeInterval((taxiing.departure ? taxiSeconds : 0) + flight)
        var latest = after, earliest = before.addingTimeInterval(flight), aboard: Date?
        if let clock {
            if let landed = clock.photos.first(where: { $0.offset == clock.arrival })?.time { latest = min(latest, landed) }
            aboard = clock.photos.last(where: { $0.offset == clock.departure && $0.time < latest })?.time
            if let aboard { earliest = max(earliest, aboard) }
        }
        guard latest.timeIntervalSince(before) >= flight else { return nil }
        let photos = photoTimes.filter { $0 > before && $0 < latest }
        var room: DateInterval?
        var later = latest
        for time in photos.reversed() {
            if later.timeIntervalSince(time) >= flight { room = DateInterval(start: time, end: later); break }
            later = time
        }
        if room == nil, later.timeIntervalSince(before) >= flight { room = DateInterval(start: before, end: later) }
        // A phone is taken off the departure's zone by landing: a stretch that ends before its last photo
        // on that zone, with time to spare, is not when it flew.
        if let found = room, found.start.addingTimeInterval((found.duration + flight) / 2 + taxiSeconds) < earliest { room = nil }
        if room == nil, latest.timeIntervalSince(before) - flight < RecallConnector.stopoverSeconds { room = DateInterval(start: before, end: latest) }
        if let room {
            let takeoff = min(max(before, room.start.addingTimeInterval((room.duration - flight) / 2)), latest.addingTimeInterval(-flight))
            return DateInterval(start: takeoff, duration: flight)
        }
        // Cabin photos split the stretches: the clock's change of zone says when it landed, between the
        // last photo on the departure's clock and the first on the arrival's; in the middle, which is
        // never more than half that time from when it did.
        guard let aboard else { return nil }
        let first = max(soonest, aboard)
        guard first <= latest else { return nil }
        let landing = first.addingTimeInterval(latest.timeIntervalSince(first) / 2)
        return DateInterval(start: landing.addingTimeInterval(-flight), duration: flight)
    }

    /// A reading taken during a flight that no aircraft could have reached: it lies farther from the
    /// readings just before and after it than the time between allows even at aircraft speed, while
    /// those two make a plausible flight. The estimate is the point on the flight line at its moment.
    public struct FlightOutlier: Equatable, Sendable {
        public let id: UUID
        public let estimate: GeoCoordinate
        public let before: UUID
        public let after: UUID
    }

    /// Faster than any airliner, with a margin for jet streams.
    static let aircraftMetersPerSecond = 340.0
    /// How far a pin may lie beyond what an aircraft covers in the time between it and a reading.
    static let pinSlackMeters = 2_000.0

    public static func flightOutliers(_ input: [Fix]) -> [FlightOutlier] { flightOutliers(input, frozen: Set(staleFixes(input).map(\.id))) }

    /// `flightOutliers`, with the ids of `staleFixes(input)` given.
    static func flightOutliers(_ input: [Fix], frozen: Set<UUID>) -> [FlightOutlier] {
        let excluded = frozen.union(input.filter { ($0.accuracyMeters ?? 0) > coarseAccuracyMeters }.map(\.id))
        let fixes = input.filter { !excluded.contains($0.id) }
            .sorted { $0.time == $1.time ? $0.id.uuidString < $1.id.uuidString : $0.time < $1.time }
        guard fixes.count >= 3 else { return [] }
        func speed(_ a: Fix, _ b: Fix) -> Double {
            GeoMath.distance(a.coordinate, b.coordinate) / max(1, b.time.timeIntervalSince(a.time))
        }
        var result: [FlightOutlier] = []
        for index in 1..<(fixes.count - 1) {
            let before = fixes[index - 1], fix = fixes[index], after = fixes[index + 1]
            let span = after.time.timeIntervalSince(before.time)
            guard span > 0, speed(before, fix) > aircraftMetersPerSecond, speed(fix, after) > aircraftMetersPerSecond,
                  speed(before, after) <= aircraftMetersPerSecond,
                  TaxiHops.isFlight(from: .init(time: before.time, coordinate: before.coordinate), to: .init(time: after.time, coordinate: after.coordinate)),
                  let estimate = GeoMath.interpolate(before.coordinate, after.coordinate,
                      fraction: min(1, max(0, fix.time.timeIntervalSince(before.time) / span))) else { continue }
            result.append(.init(id: fix.id, estimate: estimate, before: before.id, after: after.id))
        }
        return result
    }

    /// Where each set-aside photo is estimated to have been taken, when the other readings say.
    /// A photo whose position was set aside without an estimate is not in the result.
    public static func estimates(_ input: [Fix]) -> [UUID: GeoCoordinate] {
        explainedEstimates(input).mapValues(\.coordinate)
    }

    /// Why a recorded position was moved: the rule that set it aside and the readings it was moved by.
    public struct Correction: Codable, Equatable, Sendable {
        public enum Rule: String, Codable, Sendable {
            /// A linked camera repeated an old position while another camera kept moving.
            case repeatedReading
            /// The device itself recorded the position as a guess of more than a kilometre.
            case roughGuess
            /// One reading the same device could not have reached from its reading just before or after it:
            /// a jump away and back, or the first reading after a pause still holding the old place.
            /// (One case for both, so libraries stay readable by earlier builds.)
            case singleJump
            /// A reading during a flight that no aircraft could have reached.
            case unreachableInFlight
        }
        public let rule: Rule
        public let coordinate: GeoCoordinate
        public let radiusMeters: Double?
        /// The trusted readings the estimate comes from, earlier one first.
        public let witnessIDs: [UUID]
        /// For a `singleJump`: the reading went far aside and came back within minutes, a way a car could
        /// cover, rather than one no ground travel makes (`Spike.Kind.excursion`). Nil otherwise, and on
        /// corrections saved before it was recorded.
        public var briefExcursion: Bool? = nil
    }

    /// Whether an automatic estimate takes part in the route. A place this app worked out between two
    /// trusted readings but wider than a route anchor may be (`TripAnalyzer.maximumRouteAnchorUncertaintyMeters`)
    /// is shown on the maps but left off the route, where it would only cut the move it lies on: the route
    /// runs between the readings either side. A device's own rough guess stays on it, an uncertain position
    /// that leaves its move an unconfirmed gap: nothing on either side says where the traveller was.
    public static func anchorsRoutes(_ correction: Correction) -> Bool {
        correction.rule == .roughGuess || (correction.radiusMeters ?? 0) <= TripAnalyzer.maximumRouteAnchorUncertaintyMeters
    }

    /// `estimates`, each with the rule that set the reading aside and the readings that place it.
    /// When several rules apply, the same precedence as `estimates` decides.
    public static func explainedEstimates(_ input: [Fix]) -> [UUID: Correction] {
        RoutingTuning.workers > 1 ? Findings(input).explained : explainedOneByOne(input)
    }

    /// `explainedEstimates` as it was read before `Findings`: each rule asks the ones it builds on again.
    static func explainedOneByOne(_ input: [Fix]) -> [UUID: Correction] {
        explained(flightOutliers: flightOutliers(input), spikes: spikes(input), held: heldFixes(input), coarse: coarseFixes(input),
                  stale: staleFixes(input))
    }

    /// The corrections the rules' findings make, a later rule's over an earlier one's.
    private static func explained(flightOutliers: [FlightOutlier], spikes: [Spike], held: [HeldFix], coarse: [CoarseFix],
                                  stale: [StaleFix]) -> [UUID: Correction] {
        var result: [UUID: Correction] = [:]
        for outlier in flightOutliers {
            result[outlier.id] = .init(rule: .unreachableInFlight, coordinate: outlier.estimate, radiusMeters: nil, witnessIDs: [outlier.before, outlier.after])
        }
        for spike in spikes {
            result[spike.id] = .init(rule: .singleJump, coordinate: spike.estimate, radiusMeters: spike.radiusMeters, witnessIDs: [spike.before, spike.after],
                briefExcursion: spike.kind == .excursion ? true : nil)
        }
        for held in held {
            result[held.id] = .init(rule: .singleJump, coordinate: held.estimate, radiusMeters: held.radiusMeters, witnessIDs: [held.before, held.after])
        }
        for guess in coarse {
            guard let estimate = guess.estimate else { continue }
            result[guess.id] = .init(rule: .roughGuess, coordinate: estimate, radiusMeters: guess.radiusMeters,
                witnessIDs: [guess.before, guess.after].compactMap { $0 })
        }
        for stale in stale {
            result[stale.id] = .init(rule: .repeatedReading, coordinate: stale.estimate, radiusMeters: stale.radiusMeters,
                witnessIDs: [stale.before, stale.after].compactMap { $0 })
        }
        return result
    }

    /// A photo whose recorded position was set aside and that no reading can place, with the trusted
    /// readings nearest in time on either side: where and when to look for its place.
    public struct UnplacedPhoto: Equatable, Sendable {
        public let id: UUID
        public let time: Date
        /// The position the photo records, and the error the device stated for it.
        public let recorded: GeoCoordinate
        public let accuracyMeters: Double?
        /// The nearest trusted reading before and after it, of any camera, however far in time.
        public let before: Fix?
        public let after: Fix?
        /// The nearer of the two in time: a suggested place, with the time it was recorded.
        public var suggestion: Fix? {
            guard let before, let after else { return before ?? after }
            return time.timeIntervalSince(before.time) <= after.time.timeIntervalSince(time) ? before : after
        }
    }

    /// Photos whose recorded position was set aside and that no reading can place: a rough guess
    /// with no precise reading near it in time and place. They are left off the route, never
    /// deleted, and the itinerary can ask the owner about them with the suggested reading.
    /// `trusted` photos keep their own position and are never in the result. In time order.
    public static func unplacedPhotos(_ photos: [TripPhotoMoment], trusted: Set<UUID> = [], metadata: (UUID) -> PhotoMetadata?) -> [UnplacedPhoto] {
        let fixes = embeddedFixes(photos, metadata: metadata)
        let (aside, explained) = mapFindings(fixes)
        let lost = aside.subtracting(trusted).subtracting(explained.keys)
        guard !lost.isEmpty else { return [] }
        let kept = fixes.filter { !aside.contains($0.id) }.sorted { $0.time == $1.time ? $0.id.uuidString < $1.id.uuidString : $0.time < $1.time }
        return fixes.filter { lost.contains($0.id) }
            .sorted { $0.time == $1.time ? $0.id.uuidString < $1.id.uuidString : $0.time < $1.time }
            .map { fix in
                var low = 0, high = kept.count
                while low < high { let mid = (low + high) / 2; if kept[mid].time < fix.time { low = mid + 1 } else { high = mid } }
                return UnplacedPhoto(id: fix.id, time: fix.time, recorded: fix.coordinate, accuracyMeters: fix.accuracyMeters,
                    before: low > 0 ? kept[low - 1] : nil, after: low < kept.count ? kept[low] : nil)
            }
    }

    static func embeddedFixes(_ photos: [TripPhotoMoment], metadata: (UUID) -> PhotoMetadata?) -> [Fix] {
        photos.compactMap { photo -> Fix? in
            guard photo.locationBasis == .embedded, let time = photo.time, let coordinate = photo.coordinate, !coordinate.isNullIsland else { return nil }
            let recorded = metadata(photo.id)
            return .init(id: photo.id, time: time, coordinate: coordinate, camera: recorded?.camera ?? "",
                accuracyMeters: recorded?.horizontalPositioningErrorMeters, fixTime: gpsTime(recorded?.gpsTimestamp))
        }
    }

    /// Every position that should not shape the drawn route: repeated old readings, rough guesses
    /// and single readings a device could not have reached.
    public static func setAside(_ input: [Fix]) -> Set<UUID> { asides(input).all }

    /// `all`: `setAside`. `roughOnly`: those of them set aside for nothing but their stated error
    /// (over `coarseAccuracyMeters`): no repeated old reading, jump or flight outlier.
    static func asides(_ input: [Fix]) -> (all: Set<UUID>, roughOnly: Set<UUID>) {
        RoutingTuning.workers > 1 ? Findings(input).asides : asidesOneByOne(input)
    }

    /// `asides` as it was read before `Findings`: each rule asks the ones it builds on again.
    static func asidesOneByOne(_ input: [Fix]) -> (all: Set<UUID>, roughOnly: Set<UUID>) {
        asides(input, stale: staleFixes(input), spikes: spikes(input), held: heldFixes(input), flightOutliers: flightOutliers(input))
    }

    private static func asides(_ input: [Fix], stale: [StaleFix], spikes: [Spike], held: [HeldFix],
                               flightOutliers: [FlightOutlier]) -> (all: Set<UUID>, roughOnly: Set<UUID>) {
        let rough = Set(input.filter { ($0.accuracyMeters ?? 0) > coarseAccuracyMeters }.map(\.id))
        let others = Set(stale.map(\.id)).union(spikes.map(\.id)).union(held.map(\.id))
            .union(flightOutliers.map(\.id))
        return (others.union(rough), rough.subtracting(others))
    }

    /// What every rule finds in one set of readings, each rule read once: the repeated old readings
    /// first, which the others leave out, then the jumps (and the late readings, which leave the jumps
    /// out), the flight outliers and the rough guesses side by side. Each rule is a function of the
    /// readings alone, so the sets and corrections made from them are those of `asidesOneByOne` and
    /// `explainedOneByOne`, which ask the rules again for every rule built on them; the self-check
    /// reads them that way too and compares.
    struct Findings {
        let stale: [StaleFix]
        let asides: (all: Set<UUID>, roughOnly: Set<UUID>)
        let explained: [UUID: Correction]

        init(_ input: [Fix], width: Int = RoutingTuning.workers) {
            let stale = PhotoFixFusion.staleFixes(input, width: width), frozen = Set(stale.map(\.id))
            // The jumps and late readings are each camera's own (`jumpGroups`) and the rough guesses each
            // reading's own, placed by the witnesses alone, so each camera and each stretch of readings is
            // a piece of work of its own, beside the flight outliers. The rules' lists are only read as sets
            // of ids and by id (`asides`, `explained`), and no rule lists an id twice. One camera and a
            // short stretch are read as one piece each.
            enum Job { case flight, jumps([Fix]), coarse(Range<Int>) }
            enum Part { case jumps([Spike], [HeldFix]), flight([FlightOutlier]), coarse([CoarseFix]) }
            let groups = PhotoFixFusion.jumpGroups(input, frozen: frozen)
            let (sorted, precise) = PhotoFixFusion.coarseReadings(input, frozen: frozen)
            let jobs: [Job] = [.flight] + groups.map(Job.jumps) + Database.decodingParts(sorted.count, perPart: 512).map(Job.coarse)
            func part(_ job: Job) -> Part {
                switch job {
                case .flight: return .flight(PhotoFixFusion.flightOutliers(input, frozen: frozen))
                case .jumps(let group):
                    let spikes = PhotoFixFusion.spikes(ofOneCamera: group)
                    return .jumps(spikes, PhotoFixFusion.heldFixes(ofOneCamera: group, jumps: Set(spikes.map(\.id))))
                case .coarse(let range): return .coarse(PhotoFixFusion.coarseFixes(sorted[range], precise: precise))
                }
            }
            // A few readings are read faster in turn than handed to other threads.
            let parts = (try? ParallelWork.orderedMap(jobs, width: input.count < 64 ? 1 : width, observesTask: false, part))
                ?? jobs.map(part)
            var spikes: [Spike] = [], held: [HeldFix] = [], flight: [FlightOutlier] = [], coarse: [CoarseFix] = []
            for value in parts {
                switch value {
                case .jumps(let jumps, let late): spikes += jumps; held += late
                case .flight(let outliers): flight = outliers
                case .coarse(let guesses): coarse += guesses
                }
            }
            self.stale = stale
            asides = PhotoFixFusion.asides(input, stale: stale, spikes: spikes, held: held, flightOutliers: flight)
            explained = PhotoFixFusion.explained(flightOutliers: flight, spikes: spikes, held: held, coarse: coarse, stale: stale)
            if RoutingTuning.verifies {
                let again = PhotoFixFusion.asidesOneByOne(input)
                precondition(asides.all == again.all && asides.roughOnly == again.roughOnly, "readings set aside once differ")
                precondition(explained == PhotoFixFusion.explainedOneByOne(input), "corrections read once differ")
            }
        }
    }

    /// One set of readings as the route's evidence asks about it (`elsewhere`, `setAside`,
    /// `explainedEstimates`, `standingRough`), every rule read once for all of them (`Findings`).
    /// `width` 1 asks each question as before, each rule read again for every question.
    struct Reading {
        let input: [Fix]
        private let findings: Findings?
        init(_ input: [Fix], width: Int = RoutingTuning.workers) {
            self.input = input
            findings = width > 1 ? Findings(input, width: width) : nil
        }
        var asides: (all: Set<UUID>, roughOnly: Set<UUID>) { findings?.asides ?? PhotoFixFusion.asidesOneByOne(input) }
        var setAside: Set<UUID> { asides.all }
        var explainedEstimates: [UUID: Correction] { findings?.explained ?? PhotoFixFusion.explainedOneByOne(input) }
        func standingRough(corrected: Set<UUID> = []) -> Set<UUID> {
            PhotoFixFusion.standingRough(input, asides: asides, corrected: corrected)
        }
        func elsewhere(trusted: Set<UUID>, confirmed: Set<UUID>) -> Set<UUID> {
            guard let findings else {
                return PhotoFixFusion.elsewhere(input, aside: PhotoFixFusion.asidesOneByOne(input).all, stale: PhotoFixFusion.staleFixes(input),
                                                trusted: trusted, confirmed: confirmed)
            }
            let result = PhotoFixFusion.elsewhere(input, aside: findings.asides.all, stale: findings.stale, trusted: trusted, confirmed: confirmed)
            if RoutingTuning.verifies {
                precondition(result == PhotoFixFusion.elsewhere(input, aside: PhotoFixFusion.asidesOneByOne(input).all,
                    stale: PhotoFixFusion.staleFixes(input), trusted: trusted, confirmed: confirmed), "readings from elsewhere read once differ")
            }
            return result
        }
    }

    /// The largest stated error a rough reading may have and still join a line.
    static let roughestMeters = 5_000.0
    /// A rough reading's pin stands where it was read, and a line passing it by while its pin is on the
    /// map reads as a photo the line ignored. Where the points either side of it are many times farther
    /// from it than its stated error, the reading cannot reshape the hops by more than a small part, so
    /// the route passes through it; on a short route that error is the route itself, and it stays out.
    static let roughHopRatio = 10.0

    /// Whether a rough reading stands on the route between `kept` (in time order, the points that are
    /// not set aside). The one rule behind both the drawn line (`RecallTripPoints`) and the analysis'
    /// moves, so the itinerary's hops and the map agree about the photo.
    static func standsOnRoute(time: Date, coordinate: GeoCoordinate, errorMeters: Double,
                              among kept: [(time: Date, coordinate: GeoCoordinate)]) -> Bool {
        guard errorMeters <= roughestMeters else { return false }
        var low = 0, high = kept.count
        while low < high { let mid = (low + high) / 2; if kept[mid].time < time { low = mid + 1 } else { high = mid } }
        guard low > 0, low < kept.count else { return false }
        let reach = errorMeters * roughHopRatio
        return GeoMath.distance(kept[low - 1].coordinate, coordinate) >= reach
            && GeoMath.distance(coordinate, kept[low].coordinate) >= reach
    }

    /// The readings set aside for nothing but their stated error that nevertheless stand on the route
    /// between the readings that were kept (`standsOnRoute`). `corrected` readings are placed elsewhere
    /// by the app and never stand where they were recorded.
    static func standingRough(_ input: [Fix], corrected: Set<UUID> = []) -> Set<UUID> {
        standingRough(input, asides: asides(input), corrected: corrected)
    }

    /// `standingRough`, with `asides(input)` given.
    static func standingRough(_ input: [Fix], asides: (all: Set<UUID>, roughOnly: Set<UUID>), corrected: Set<UUID>) -> Set<UUID> {
        let (all, roughOnly) = asides
        guard !roughOnly.isEmpty else { return [] }
        let kept = input.filter { !all.contains($0.id) }.sorted { $0.time < $1.time }.map { (time: $0.time, coordinate: $0.coordinate) }
        guard !kept.isEmpty else { return [] }
        return Set(input.filter { roughOnly.contains($0.id) && !corrected.contains($0.id) }.compactMap { fix in
            standsOnRoute(time: fix.time, coordinate: fix.coordinate, errorMeters: fix.accuracyMeters ?? 0, among: kept) ? fix.id : nil
        })
    }

    static let witnessWindow: TimeInterval = 10 * 60
    /// A frozen run this old has lost its position source (see `staleFixes`).
    static let longRunSeconds: TimeInterval = 15 * 60
    static let longRunWitnessWindow: TimeInterval = 60 * 60
    static let minimumOffsetMeters = 120.0

    /// The fewest readings whose cameras' frozen runs are found side by side; fewer are found in turn.
    static let sideBySideStaleReadings = 4096

    public static func staleFixes(_ input: [Fix], width: Int = RoutingTuning.workers) -> [StaleFix] {
        let fixes = input.sorted { $0.time == $1.time ? $0.id.uuidString < $1.id.uuidString : $0.time < $1.time }
        // Frozen runs, per camera, in that camera's own order. Each camera's runs are its own readings'
        // alone: the cameras side by side, their runs written in the order the cameras were gone through.
        typealias Frozen = (count: Int, seconds: TimeInterval, start: Date, first: UUID)
        var run: [UUID: Frozen] = [:]
        let cameras = Array(Dictionary(grouping: fixes.indices, by: { fixes[$0].camera }).values)
        let found = ParallelWork.mapInOrder(cameras, width: fixes.count < sideBySideStaleReadings ? 1 : width) { own -> [(UUID, Frozen)] in
            var frozen: [(UUID, Frozen)] = []
            var start = 0
            while start < own.count {
                var end = start
                while end + 1 < own.count, GeoMath.distance(fixes[own[start]].coordinate, fixes[own[end + 1]].coordinate) <= 1 { end += 1 }
                let seconds = fixes[own[end]].time.timeIntervalSince(fixes[own[start]].time)
                if end > start, seconds >= 60 {
                    for index in start...end { frozen.append((fixes[own[index]].id, (end - start + 1, seconds, fixes[own[start]].time, fixes[own[start]].id))) }
                }
                start = end + 1
            }
            return frozen
        }
        for frozen in found { for (id, value) in frozen { run[id] = value } }
        guard !run.isEmpty else { return [] }
        // Witnesses are fixes that are not themselves part of a frozen run.
        let witnesses = fixes.filter { run[$0.id] == nil && ($0.accuracyMeters ?? 0) <= coarseAccuracyMeters }
        guard !witnesses.isEmpty else { return [] }
        // Each camera's own readings that are not rough guesses, in time order (indexes into `fixes`),
        // so a frozen photo finds its camera's next fresh reading without reading the whole trip.
        let ownReadings = Dictionary(grouping: fixes.indices.filter { (fixes[$0].accuracyMeters ?? 0) <= coarseAccuracyMeters },
            by: { fixes[$0].camera })
        func nextFresh(after fix: Fix, within window: TimeInterval?, outsideRuns: Bool) -> Fix? {
            guard let own = ownReadings[fix.camera] else { return nil }
            var low = 0, high = own.count
            while low < high { let mid = (low + high) / 2; if fixes[own[mid]].time <= fix.time { low = mid + 1 } else { high = mid } }
            for position in low..<own.count {
                let candidate = fixes[own[position]]
                if let window, candidate.time.timeIntervalSince(fix.time) > window { return nil }
                if outsideRuns, run[candidate.id] != nil { continue }
                if GeoMath.distance(candidate.coordinate, fix.coordinate) > 1 { return candidate }
            }
            return nil
        }
        // The witnesses far from a long frozen run, gathered once per run as its photos go by: the
        // two latest of them before the photo. Begun again when a photo of the run stands elsewhere
        // within its metre, so every photo is judged from its own coordinate.
        var farByRun: [UUID: (coordinate: GeoCoordinate, scanned: Int, far: [Fix])] = [:]
        var result: [StaleFix] = []
        var next = 0
        for fix in fixes {
            guard let frozen = run[fix.id] else { continue }
            while next < witnesses.count, witnesses[next].time < fix.time { next += 1 }
            // A camera that has kept one reading to the metre for a quarter of an hour, while another
            // camera's photos in that time are far from it, lost its position source (a camera fed by a
            // phone it is no longer paired with): its photos are placed between the other camera's
            // readings up to an hour away. Photos taken early in the run, before it is that old, keep the
            // ten-minute rule.
            // Two such readings at least, and the camera's own next fresh reading within the hour, if
            // there is one, must not stay by the frozen place (then its holder stayed there too).
            var index = next - 1
            var long = false
            if frozen.count >= 3, fix.time.timeIntervalSince(frozen.start) >= longRunSeconds {
                var state = farByRun[frozen.first].flatMap { $0.coordinate == fix.coordinate ? $0 : nil }
                    ?? (coordinate: fix.coordinate, scanned: witnesses.firstIndex { $0.time >= frozen.start } ?? witnesses.count, far: [])
                while state.scanned < next {
                    // Away from the frozen place, as far as the traveller could have gone on the ground since
                    // it froze: farther is someone else's camera (a friend's photos from home), not this trip.
                    let witness = witnesses[state.scanned]
                    let away = GeoMath.distance(witness.coordinate, fix.coordinate)
                    let reach = RecallConnectorBuilder.groundMetersPerSecond * max(60, witness.time.timeIntervalSince(frozen.start))
                    if witness.camera != fix.camera, away >= spikeMeters, away <= reach {
                        state.far = [witness] + state.far.prefix(1)
                    }
                    state.scanned += 1
                }
                farByRun[frozen.first] = state
                let far = state.far
                let fresh = nextFresh(after: fix, within: longRunWitnessWindow, outsideRuns: true)
                long = far.count == 2 && fresh.map { own in
                    GeoMath.distance(own.coordinate, far[0].coordinate) < GeoMath.distance(own.coordinate, fix.coordinate)
                } ?? true
            }
            let window = long ? longRunWitnessWindow : witnessWindow
            // Nearest witness from another camera on each side, within the window.
            var before: Fix?, after: Fix?
            index = next - 1
            while index >= 0, fix.time.timeIntervalSince(witnesses[index].time) <= window {
                if witnesses[index].camera != fix.camera { before = witnesses[index]; break }
                index -= 1
            }
            index = next
            while index < witnesses.count, witnesses[index].time.timeIntervalSince(fix.time) <= window {
                if witnesses[index].camera != fix.camera { after = witnesses[index]; break }
                index += 1
            }
            guard before != nil || after != nil else { continue }
            let estimate: GeoCoordinate
            var radius = 100.0
            if let before, let after {
                let span = after.time.timeIntervalSince(before.time)
                let fraction = span > 0 ? fix.time.timeIntervalSince(before.time) / span : 0
                guard let between = GeoMath.interpolate(before.coordinate, after.coordinate, fraction: min(1, max(0, fraction))) else { continue }
                estimate = between
                radius = max(radius, GeoMath.distance(before.coordinate, after.coordinate) / 2)
            } else {
                // One-sided evidence is weaker: the witness must be close in time, or out of the frozen
                // reading's reach on the ground and confirmed by the frozen camera's own next fresh reading,
                // which the witness reaches on the ground and the frozen reading does not (a camera on a
                // train that kept the station's place while a phone on board moved on). Another person's
                // phone far away is no witness: the frozen camera's next reading does not follow it.
                guard let only = before ?? after else { continue }
                let lag = abs(only.time.timeIntervalSince(fix.time))
                radius = 150
                if long { radius = min(5_000, max(radius, lag * 3)) }
                else if lag > witnessWindow / 2 {
                    func reaches(_ a: Fix, _ b: Fix) -> Bool {
                        GeoMath.distance(a.coordinate, b.coordinate) <= RecallConnectorBuilder.groundMetersPerSecond * max(1, abs(b.time.timeIntervalSince(a.time)))
                    }
                    guard !reaches(fix, only), let fresh = nextFresh(after: fix, within: nil, outsideRuns: false),
                          reaches(only, fresh), !reaches(fix, fresh) else { continue }
                    // Minutes from the witness, the traveller may have gone on since.
                    radius = lag * spikeMetersPerSecond
                }
                estimate = only.coordinate
            }
            // The witnesses must agree with one another. If any other camera, within a minute of this
            // photo, points somewhere else again, there is no consensus to prefer and nothing is decided.
            var contradicted = false
            index = next - 1
            while index >= 0, fix.time.timeIntervalSince(witnesses[index].time) <= 60 {
                if witnesses[index].camera != fix.camera, GeoMath.distance(witnesses[index].coordinate, estimate) > max(150, radius) { contradicted = true }
                index -= 1
            }
            index = next
            while index < witnesses.count, witnesses[index].time.timeIntervalSince(fix.time) <= 60 {
                if witnesses[index].camera != fix.camera, GeoMath.distance(witnesses[index].coordinate, estimate) > max(150, radius) { contradicted = true }
                index += 1
            }
            guard !contradicted else { continue }
            // Every witness must disagree with the frozen reading, not just their midpoint.
            let offset = GeoMath.distance(fix.coordinate, estimate)
            guard offset >= minimumOffsetMeters,
                  [before, after].compactMap({ $0 }).allSatisfy({ GeoMath.distance($0.coordinate, fix.coordinate) >= minimumOffsetMeters * 0.75 }) else { continue }
            result.append(.init(id: fix.id, estimate: estimate, radiusMeters: radius, before: before?.id, after: after?.id,
                offsetMeters: offset, runCount: frozen.count, runSeconds: frozen.seconds, runStart: frozen.start))
        }
        // A frozen photo between two photos of its run that were both placed elsewhere repeats the same
        // old place: unless another camera came back near that place in the meantime, it is placed
        // between the witnesses of those two at its moment, as they are.
        let placed = Dictionary(result.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        let byID = Dictionary(fixes.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        var mates: [UUID: [Fix]] = [:]
        for fix in fixes { if let frozen = run[fix.id] { mates[frozen.first, default: []].append(fix) } }
        for (_, own) in mates where own.count >= 3 {
            var previous: Int?
            for index in own.indices {
                if placed[own[index].id] != nil { previous = index; continue }
                guard let low = previous, let high = own[(index + 1)...].firstIndex(where: { placed[$0.id] != nil }),
                      let lower = placed[own[low].id], let upper = placed[own[high].id], let frozen = run[own[index].id] else { continue }
                let fix = own[index]
                let around = [lower.before, lower.after, upper.before, upper.after].compactMap { $0.flatMap { byID[$0] } }
                guard let before = around.filter({ $0.time <= fix.time }).max(by: { $0.time < $1.time }),
                      let after = around.filter({ $0.time >= fix.time }).min(by: { $0.time < $1.time }),
                      !witnesses.contains(where: { $0.camera != fix.camera && $0.time >= before.time && $0.time <= after.time
                          && GeoMath.distance($0.coordinate, fix.coordinate) < minimumOffsetMeters }) else { continue }
                let span = after.time.timeIntervalSince(before.time)
                let fraction = span > 0 ? fix.time.timeIntervalSince(before.time) / span : 0
                guard let estimate = GeoMath.interpolate(before.coordinate, after.coordinate, fraction: min(1, max(0, fraction))) else { continue }
                let offset = GeoMath.distance(fix.coordinate, estimate)
                guard offset >= minimumOffsetMeters else { continue }
                result.append(.init(id: fix.id, estimate: estimate, radiusMeters: max(100, GeoMath.distance(before.coordinate, after.coordinate) / 2),
                    before: before.id, after: after.id, offsetMeters: offset, runCount: frozen.count, runSeconds: frozen.seconds, runStart: frozen.start))
            }
        }
        return result
    }

    /// A reading an estimate was made from, where it was when the estimate was made.
    public struct Anchor: Equatable, Sendable {
        public let id: UUID
        public let coordinate: GeoCoordinate
        public let time: Date
        init(_ fix: Fix) { id = fix.id; coordinate = fix.coordinate; time = fix.time }
    }

    /// An estimated place and how it was made from the readings around it in time: the point
    /// `fraction` of the way from `from` to `to`, or the place of `from` alone when `to` is nil.
    /// An estimate with no `from` was not made from neighbouring readings.
    public struct Placement: Equatable, Sendable {
        public let coordinate: GeoCoordinate
        public let from: Anchor?
        public let to: Anchor?
        public let fraction: Double
        /// Taken in the air on a flight between `from` and `to`: `fraction` is the share of the flight
        /// flown at its moment, and the place is on the flight line (`airborne`).
        public internal(set) var onFlightPath = false
    }

    /// Where every photo of a trip that has no trusted position of its own is placed: set-aside
    /// readings at their fusion estimate, photos without GPS between the trusted positions around them.
    /// `trusted` photos keep their own position: the owner chose it over the estimate.
    public static func placements(_ photos: [TripPhotoMoment], trusted: Set<UUID> = [], metadata: (UUID) -> PhotoMetadata?) -> [UUID: GeoCoordinate] {
        anchoredPlacements(photos, trusted: trusted, metadata: metadata).mapValues(\.coordinate)
    }

    /// `placements`, each with the readings it was made from, so it can be made again from where a
    /// map stands those readings (`following`).
    /// - Parameter modes: what the owner said about flying: a photo is put in the air only on a hop the map draws as a flight.
    public static func anchoredPlacements(_ photos: [TripPhotoMoment], trusted: Set<UUID> = [], modes: FlightModes = .init(),
                                          metadata: (UUID) -> PhotoMetadata?) -> [UUID: Placement] {
        anchoredPlacements(photos, trusted: trusted, modes: modes, away: [], metadata: metadata)
    }

    /// `anchoredPlacements`, with the photos in `away` (from somewhere the traveller was not) left out
    /// of every flight: they say nothing of when the traveller flew, and are not put in the air.
    static func anchoredPlacements(_ photos: [TripPhotoMoment], trusted: Set<UUID>, modes: FlightModes, away: Set<UUID>,
                                   metadata: (UUID) -> PhotoMetadata?) -> [UUID: Placement] {
        let fixes = embeddedFixes(photos, metadata: metadata)
        let byID = Dictionary(fixes.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        // The estimates and the readings set aside are read from one reading of every rule (`Findings`), and
        // the readings that were not refreshed among those it keeps (`mapFindings`).
        let (setAsideFixes, estimates) = mapFindings(fixes)
        var result: [UUID: Placement] = [:]
        for (id, correction) in estimates where !trusted.contains(id) {
            // Every rule places the reading on the line between its witnesses at its moment, or at
            // its one witness.
            let witnesses = correction.witnessIDs.compactMap { byID[$0] }
            var placement = Placement(coordinate: correction.coordinate, from: nil, to: nil, fraction: 0)
            if witnesses.count == 2, let time = byID[id]?.time {
                let span = witnesses[1].time.timeIntervalSince(witnesses[0].time)
                let fraction = span > 0 ? min(1, max(0, time.timeIntervalSince(witnesses[0].time) / span)) : 0
                placement = Placement(coordinate: correction.coordinate, from: .init(witnesses[0]), to: .init(witnesses[1]), fraction: fraction)
            } else if witnesses.count == 1, correction.witnessIDs.count == 1 {
                placement = Placement(coordinate: correction.coordinate, from: .init(witnesses[0]), to: nil, fraction: 0)
            }
            result[id] = placement
        }
        let aside = setAsideFixes.subtracting(trusted)
        let unlocated = photos.compactMap { photo -> (id: UUID, time: Date)? in
            guard photo.coordinate == nil || photo.coordinate?.isNullIsland == true, let time = photo.time else { return nil }
            return (photo.id, time)
        }
        let kept = fixes.filter { !aside.contains($0.id) }
        // A set-aside reading taken in the air stands on the flight as a photo without a position taken then does;
        // so does a rough guess nothing placed (a phone in a cabin guessing the departure's place for hours).
        let readings = fixes.filter { aside.contains($0.id) && (result[$0.id] != nil || ($0.accuracyMeters ?? 0) > coarseAccuracyMeters) }
            .map { (id: $0.id, time: $0.time) }
        let context = flightContext(photos, kept: kept, modes: modes, away: away, metadata: metadata)
        // A photo whose text names its place stands there, and the photos around it are placed from it.
        var named: [Fix] = []
        if !modes.namedPlaces.isEmpty {
            for photo in unlocated where !trusted.contains(photo.id) && !away.contains(photo.id) {
                guard let place = modes.namedPlaces[photo.id] else { continue }
                let fix = Fix(id: photo.id, time: photo.time, coordinate: place, camera: "")
                result[photo.id] = Placement(coordinate: place, from: .init(fix), to: nil, fraction: 0)
                named.append(fix)
            }
        }
        let others = named.isEmpty ? unlocated : unlocated.filter { result[$0.id] == nil }
        for (id, placement) in timePlacements(unlocated: others, trusted: kept + named, aside: readings, context: context) { result[id] = placement }
        // A ticket's flight places what nothing else did, from the trip's own positions (set aside or not:
        // `ticketPhases(_:unreachable:modes:metadata:)` reads them the same way).
        let flights = ticketPhases(photos: unlocated.filter { !away.contains($0.id) }, kept: fixes, modes: modes)
        for (id, placement) in ticketPlacements(flights, unlocated: unlocated) where result[id] == nil { result[id] = placement }
        return result
    }

    /// `ticketPhases` of a trip's photos as `anchoredPlacements` reads them: those without a position of their
    /// own, but those from somewhere the traveller was not (`unreachable`), against every recorded position.
    public static func ticketPhases(_ photos: [TripPhotoMoment], unreachable: Set<UUID> = [], modes: FlightModes,
                                    metadata: (UUID) -> PhotoMetadata?) -> [TicketPhases] {
        guard modes.infersFlights, !modes.tickets.isEmpty else { return [] }
        let unlocated = photos.compactMap { photo -> (id: UUID, time: Date)? in
            guard photo.coordinate == nil || photo.coordinate?.isNullIsland == true, let time = photo.time, !unreachable.contains(photo.id) else { return nil }
            return (photo.id, time)
        }
        return ticketPhases(photos: unlocated, kept: embeddedFixes(photos, metadata: metadata), modes: modes)
    }

    /// A ticket's flight as the photos around it tell it, read from the scene the local model saw in each:
    /// where the traveller was before it left (`origin`), on board (`aloft`), and after it came down
    /// (`destination`), and when it came down. Worked out once and used for the photos' places, the
    /// itinerary's groups and the map's line alike.
    public struct TicketPhases: Equatable, Sendable {
        public enum Phase: Equatable, Sendable { case origin, aloft, destination }
        public let ticket: FlightTicketLeg
        /// When it came down: the first run of photos at an airport after the usual flying time less
        /// `landingLead`, within `landingSlack` of that time; the usual flying time when no run says.
        public let landed: Date
        /// When it left: the departure, or later when photos at the airport went on after it (a delayed flight).
        public let tookOff: Date
        public let phases: [UUID: Phase]
        public init(ticket: FlightTicketLeg, landed: Date, tookOff: Date? = nil, phases: [UUID: Phase]) {
            self.ticket = ticket; self.landed = landed; self.tookOff = tookOff ?? ticket.departure; self.phases = phases
        }
    }
    static let landingLead: TimeInterval = 45 * 60, landingSlack: TimeInterval = 3600
    /// How long after the usual flying time photos can still tell the landing: a flight against the wind, a
    /// longer route, a hold.
    static let landingLate: TimeInterval = 3 * 3600
    /// How long before a flight the photos at an airport are taken there, and after it the photos on the way out.
    static let airportBefore: TimeInterval = 3 * 3600, airportAfter: TimeInterval = 2 * 3600
    /// A break this long between photos ends a stay at an airport.
    static let airportGap: TimeInterval = 3600

    /// `TicketPhases` for each of the trip's tickets that no position shows (`FlightTicketLeg.isUnseen`), on a
    /// trip and a day the owner did not say had no flight, from `photos` (those without a position of their own).
    /// - On board: every photo from the departure until it came down, whatever its scene.
    /// - Before: going back from the departure, photos at the airport, indoors or of no read scene, until one
    ///   seen on the way somewhere (`PhotoSceneContext.away`), a break of `airportGap`, or `airportBefore`.
    /// - After: from the landing on, every photo (a cabin seen while taxiing too) until two in a row seen on
    ///   the way somewhere, a break of `airportGap`, or `airportAfter`.
    public static func ticketPhases(photos: [(id: UUID, time: Date)], kept: [Fix], modes: FlightModes) -> [TicketPhases] {
        guard modes.infersFlights, !modes.tickets.isEmpty else { return [] }
        let positions = kept.filter { !$0.coordinate.isNullIsland }.map { (time: $0.time, coordinate: $0.coordinate) }.sorted { $0.time < $1.time }
        let ordered = photos.sorted { ($0.time, $0.id.uuidString) < ($1.time, $1.id.uuidString) }
        func scene(_ id: UUID) -> String? { modes.scenes[id] ?? (modes.cabin.contains(id) ? PhotoSceneContext.cabin : nil) }
        func away(_ id: UUID) -> Bool { scene(id).map(PhotoSceneContext.away.contains) ?? false }
        func atAirport(_ id: UUID) -> Bool { scene(id).map(PhotoSceneContext.airport.contains) ?? false }
        var result: [TicketPhases] = []
        for ticket in modes.tickets where ticket.isUnseen(by: positions) {
            let paced = ticket.pacedArrival
            guard !modes.isGround(DateInterval(start: ticket.departure, end: paced)),
                  !modes.grounded.contains(where: { $0.contains(ticket.departure) }) else { continue }
            // The landing: the first two photos in a row at an airport from a little before the usual flying time.
            var landed = paced
            let late = ordered.filter { $0.time >= paced.addingTimeInterval(-landingLead) && $0.time <= paced.addingTimeInterval(landingLate) }
            if let index = late.indices.dropLast().first(where: { atAirport(late[$0].id) && atAirport(late[$0 + 1].id) }) {
                landed = max(late[index].time, paced.addingTimeInterval(-landingSlack), ticket.departure.addingTimeInterval(600))
            } else {
                // No run at an airport: still aboard after the usual flying time, it came down after the last
                // cabin photo of the run that goes on from it (no break of `airportGap`, none seen elsewhere).
                var previous = paced, lastCabin: Date?
                for photo in late where photo.time >= paced {
                    guard photo.time.timeIntervalSince(previous) <= airportGap, !away(photo.id) else { break }
                    if scene(photo.id) == PhotoSceneContext.cabin { lastCabin = photo.time }
                    previous = photo.time
                }
                if let lastCabin { landed = lastCabin.addingTimeInterval(60) }
            }
            var phases: [UUID: TicketPhases.Phase] = [:]
            // A delayed flight: photos at the airport after the departure, before any taken elsewhere, are still at its gate.
            var tookOff = ticket.departure
            for photo in ordered where photo.time >= ticket.departure && photo.time < landed {
                guard atAirport(photo.id), photo.time.timeIntervalSince(tookOff) <= airportGap else { break }
                phases[photo.id] = .origin; tookOff = photo.time
            }
            for photo in ordered where photo.time >= ticket.departure && photo.time < landed && phases[photo.id] == nil { phases[photo.id] = .aloft }
            if tookOff != ticket.departure, let first = ordered.first(where: { phases[$0.id] == .aloft }) { tookOff = first.time }
            var previous = ticket.departure
            for photo in ordered.filter({ $0.time < ticket.departure }).reversed() {
                guard ticket.departure.timeIntervalSince(photo.time) <= airportBefore, previous.timeIntervalSince(photo.time) <= airportGap,
                      !away(photo.id), scene(photo.id) != PhotoSceneContext.cabin else { break }
                phases[photo.id] = .origin; previous = photo.time
            }
            let after = ordered.filter { $0.time >= landed && $0.time <= landed.addingTimeInterval(airportAfter) }
            previous = landed
            for (index, photo) in after.enumerated() {
                guard photo.time.timeIntervalSince(previous) <= airportGap,
                      !(away(photo.id) && index + 1 < after.count && away(after[index + 1].id)) else { break }
                phases[photo.id] = .destination; previous = photo.time
            }
            result.append(TicketPhases(ticket: ticket, landed: landed, tookOff: tookOff, phases: phases))
        }
        return result
    }

    /// Where the photos of each ticket's flight stand (`ticketPhases`): at the origin before it left, on
    /// the flight line at the share of the flight flown at their moment while on board, at the destination
    /// after it came down. Each is an estimate.
    static func ticketPlacements(unlocated: [(id: UUID, time: Date)], kept: [Fix], modes: FlightModes) -> [UUID: Placement] {
        ticketPlacements(ticketPhases(photos: unlocated, kept: kept, modes: modes), unlocated: unlocated)
    }
    static func ticketPlacements(_ flights: [TicketPhases], unlocated: [(id: UUID, time: Date)]) -> [UUID: Placement] {
        var result: [UUID: Placement] = [:]
        for flight in flights {
            let ticket = flight.ticket
            let origin = Fix(id: ticket.readingID(0), time: flight.tookOff, coordinate: ticket.origin, camera: "")
            let destination = Fix(id: ticket.readingID(1), time: flight.landed, coordinate: ticket.destination, camera: "")
            let span = flight.landed.timeIntervalSince(flight.tookOff)
            for photo in unlocated {
                switch flight.phases[photo.id] {
                case .origin: result[photo.id] = Placement(coordinate: ticket.origin, from: .init(origin), to: nil, fraction: 0)
                case .destination: result[photo.id] = Placement(coordinate: ticket.destination, from: .init(destination), to: nil, fraction: 0)
                case .aloft:
                    let fraction = span > 0 ? min(1, max(0, photo.time.timeIntervalSince(flight.tookOff) / span)) : 0
                    guard let point = GeoMath.interpolate(ticket.origin, ticket.destination, fraction: fraction) else { continue }
                    result[photo.id] = Placement(coordinate: point, from: .init(origin), to: .init(destination), fraction: fraction, onFlightPath: true)
                case nil: break
                }
            }
        }
        return result
    }

    /// The photos a flight is looked for among (`FlightContext`): every timed photo of a device that
    /// recorded a reading the trip keeps, but those in `away`, with the zone its clock showed.
    static func flightContext(_ photos: [TripPhotoMoment], kept: [Fix], modes: FlightModes, away: Set<UUID>,
                              metadata: (UUID) -> PhotoMetadata?) -> FlightContext {
        var context = FlightContext()
        context.modes = modes
        let aboard = Set(kept.filter { !away.contains($0.id) }.map(\.camera))
        context.aboard = aboard
        let keptIDs = Set(kept.map(\.id))
        for photo in photos where !away.contains(photo.id) {
            guard let time = photo.time else { continue }
            let recorded = metadata(photo.id)
            let camera = recorded?.camera ?? ""
            context.cameras[photo.id] = camera
            if photo.locationBasis == .humanAnchor, let pinned = photo.coordinate, !pinned.isNullIsland {
                context.pins.append(Fix(id: photo.id, time: time, coordinate: pinned, camera: camera))
            }
            let clock = clockOffset(wall: recorded?.capturedAt, time: time)
            if keptIDs.contains(photo.id), let clock { context.clocks[photo.id] = clock }
            guard aboard.contains(camera) else { continue }
            context.stamps.append(.init(time: time, camera: camera, clock: clock, cabin: modes.cabin.contains(photo.id) ? true : modes.seen.contains(photo.id) ? false : nil))
        }
        context.stamps.sort { $0.time < $1.time }
        return context
    }

    /// Photos taken where the traveller was not: every position nobody could have gone to and come
    /// back from in time (`RecallConnectorBuilder.impossibleExcursions`), and every photo of a device
    /// such a jump of at least `farMeters` proves was elsewhere (someone else's phone whose pictures
    /// were received) taken that far from the traveller's own photos on both sides of it. The named
    /// device with the most photos is the traveller's and is never judged so. The test is physical
    /// and regional nowhere: distances, times and the device label only.
    /// `input` should leave out the readings `setAside` moves or drops (a frozen camera's repeated old
    /// place is no witness of where anyone was) unless the owner kept them. `pinned` photos are the
    /// owner's: they stay, as the route keeps them (`RecallConnectorBuilder.loneJumps`, `farExcursions`),
    /// and they prove nothing against their device.
    public static func unreachable(_ input: [Fix], pinned: Set<UUID> = []) -> Set<UUID> {
        let fixes = input.filter { !$0.coordinate.isNullIsland }
            .sorted { $0.time == $1.time ? $0.id.uuidString < $1.id.uuidString : $0.time < $1.time }
        func jumps(_ fixes: [Fix]) -> [RecallConnectorBuilder.Excursion] {
            RecallConnectorBuilder.impossibleExcursions(fixes.map { .init(time: $0.time, coordinate: $0.coordinate, pinned: pinned.contains($0.id)) })
                .filter { !pinned.contains(fixes[$0.index].id) }
        }
        let excursions = jumps(fixes)
        // A photo without a device label is no device, and no traveller's either.
        let counts = Dictionary(grouping: fixes.filter { !$0.camera.isEmpty }, by: \.camera).mapValues(\.count)
        let own = counts.max { $0.value == $1.value ? $0.key > $1.key : $0.value < $1.value }?.key
        let elsewhere = Set(excursions.compactMap { excursion -> String? in
            let camera = fixes[excursion.index].camera
            guard !camera.isEmpty, camera != own, excursion.meters >= farMeters,
                  fixes[excursion.before].camera != camera, fixes[excursion.after].camera != camera else { return nil }
            return camera
        })
        guard !elsewhere.isEmpty else { return Set(excursions.map { fixes[$0.index].id }) }
        var result = Set(excursions.map { fixes[$0.index] }.filter { elsewhere.contains($0.camera) }.map(\.id))
        let witnesses = fixes.indices.filter { !elsewhere.contains(fixes[$0].camera) }
        var next = 0
        for index in fixes.indices where elsewhere.contains(fixes[index].camera) && !pinned.contains(fixes[index].id) {
            while next < witnesses.count, witnesses[next] < index { next += 1 }
            let sides = [next > 0 ? witnesses[next - 1] : nil, next < witnesses.count ? witnesses[next] : nil].compactMap { $0 }
            if !sides.isEmpty, sides.allSatisfy({ GeoMath.distance(fixes[$0].coordinate, fixes[index].coordinate) >= farMeters }) {
                result.insert(fixes[index].id)
            }
        }
        // Without those, the traveller's own photos are read again: one taken between two of the
        // other device's is no excursion of theirs.
        let rest = fixes.filter { !result.contains($0.id) }
        return result.union(jumps(rest).map { rest[$0.index].id })
    }
    /// `unreachable` as the route's evidence is built: the readings `setAside` moves or drops are left
    /// out (they are judged where the app places them), and the owner's (`trusted`, `confirmed`) stay.
    /// A frozen reading is left out only when its camera could have been with the traveller when it
    /// froze: its place lies within a ground vehicle's reach, since the freeze, of the nearest other
    /// camera's reading before or after it (the reach `staleFixes` asks of a long run's witnesses).
    /// Farther, it is someone else's cached place (a friend's phone at home) and is judged as recorded.
    static func elsewhere(_ fixes: [Fix], trusted: Set<UUID>, confirmed: Set<UUID>) -> Set<UUID> {
        Reading(fixes).elsewhere(trusted: trusted, confirmed: confirmed)
    }

    /// `elsewhere`, with `setAside(fixes)` and `staleFixes(fixes)` given.
    fileprivate static func elsewhere(_ fixes: [Fix], aside: Set<UUID>, stale: [StaleFix], trusted: Set<UUID>, confirmed: Set<UUID>) -> Set<UUID> {
        let kept = trusted.union(confirmed)
        var moved = aside.subtracting(trusted)
        let frozen = stale.filter { moved.contains($0.id) }
        if !frozen.isEmpty {
            let byID = Dictionary(fixes.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
            let witnesses = fixes.filter { !moved.contains($0.id) && !$0.coordinate.isNullIsland }.sorted { $0.time < $1.time }
            var outOfReach: Set<UUID> = []
            for stale in frozen {
                guard let fix = byID[stale.id] else { continue }
                func reaches(_ witness: Fix) -> Bool {
                    GeoMath.distance(witness.coordinate, fix.coordinate)
                        <= RecallConnectorBuilder.groundMetersPerSecond * max(60, abs(witness.time.timeIntervalSince(stale.runStart)))
                }
                var low = 0, high = witnesses.count
                // The witnesses are the other cameras' readings around the moment it froze, not around
                // this reading: after a flight the travellers are already beyond any ground reach.
                while low < high { let mid = (low + high) / 2; if witnesses[mid].time < stale.runStart { low = mid + 1 } else { high = mid } }
                let before = witnesses[..<low].last { $0.camera != fix.camera }
                let after = witnesses[low...].first { $0.camera != fix.camera }
                if ![before, after].contains(where: { $0.map(reaches) == true }) { outOfReach.insert(fix.id) }
            }
            moved.subtract(outOfReach)
        }
        return unreachable(fixes.filter { !moved.contains($0.id) }, pinned: kept).subtracting(kept)
    }
    /// The distance from which `RecallConnectorBuilder.farExcursions` follows the trip over hours.
    static let farMeters = 300_000.0

    /// `anchoredPlacements`, with every estimate made from a reading in `unreachable` (a photo from
    /// somewhere nobody could have been at its moment, `RecallConnectorBuilder.impossibleExcursions`)
    /// made again from the readings without it. One that cannot be made without it is not made: a
    /// photo placed on the way to somewhere the traveller was not stands nowhere. A flight such a
    /// reading cut in two is a flight again without it, and the photos taken in the air on it stand on it.
    public static func anchoredPlacements(_ photos: [TripPhotoMoment], trusted: Set<UUID> = [], unreachable: Set<UUID>,
                                          modes: FlightModes = .init(), metadata: (UUID) -> PhotoMetadata?) -> [UUID: Placement] {
        var result = anchoredPlacements(photos, trusted: trusted, modes: modes, away: unreachable, metadata: metadata)
        let witnessed = result.filter { [$0.value.from?.id, $0.value.to?.id].contains { $0.map(unreachable.contains) == true } }.keys
        guard !unreachable.isEmpty else { return result }
        if witnessed.isEmpty {
            // Then only a flight such a reading cut in two can change: one of them taken next to a photo
            // without a position that has no estimate. Looked for cheaply, so a trip without one is read once.
            let readings = embeddedFixes(photos, metadata: metadata).filter { !$0.coordinate.isNullIsland }.sorted { $0.time < $1.time }
            let split = photos.contains { photo in
                guard photo.coordinate == nil || photo.coordinate?.isNullIsland == true, let time = photo.time, result[photo.id] == nil else { return false }
                var low = 0, high = readings.count
                while low < high { let mid = (low + high) / 2; if readings[mid].time < time { low = mid + 1 } else { high = mid } }
                return (low > 0 && unreachable.contains(readings[low - 1].id)) || (low < readings.count && unreachable.contains(readings[low].id))
            }
            guard split else { return result }
        }
        let again = anchoredPlacements(photos.filter { !unreachable.contains($0.id) }, trusted: trusted, modes: modes, away: [], metadata: metadata)
        for id in witnessed { result[id] = again[id] }
        // A flight the reading split, made again without it: its photos taken in the air stand on it.
        for (id, placement) in again where placement.onFlightPath && result[id] == nil { result[id] = placement }
        return result
    }

    /// Where a map stands each estimated photo when it stands some of the readings the estimates were
    /// made from somewhere else (on the road it draws, `RecallPhotoDisplayPosition`): each estimate
    /// made again by its own rule from where those readings stand, so the photo stays between them.
    /// An estimate none of whose readings moved, and one not made from neighbouring readings, stay
    /// exactly where they were. An estimate the owner confirmed follows like any other: confirming
    /// keeps the estimate (its readings and its moment between them), not a coordinate, so the photo
    /// stays where it stood when the owner confirmed it. Linear in the estimates.
    /// - Parameter moved: where the map stands a reading, by reading, when not where it was recorded.
    public static func following(_ placements: [UUID: Placement], moved: [UUID: GeoCoordinate]) -> [UUID: GeoCoordinate] {
        guard !moved.isEmpty else { return placements.mapValues(\.coordinate) }
        return Dictionary(uniqueKeysWithValues: placements.map { id, placement -> (UUID, GeoCoordinate) in
            guard let from = placement.from,
                  moved[from.id] != nil || placement.to.map({ moved[$0.id] != nil }) == true else { return (id, placement.coordinate) }
            let start = moved[from.id] ?? from.coordinate
            guard let to = placement.to else { return (id, start) }
            let end = moved[to.id] ?? to.coordinate
            return (id, GeoMath.interpolate(start, end, fraction: placement.fraction) ?? placement.coordinate)
        })
    }
}
