import Foundation

/// A camera-clock check by the light in the photos. The local model reads only what light a photo
/// shows; the app computes where the sun stood at the photo's time and place, and compares. When
/// most of one camera's readable photos disagree with the sun, its clock is likely off: that is
/// shown as an inferred line on the photo, and only the owner moves the clock (시간 고치기).
public enum PhotoClockLight {
    public static let task = "clock.light"
    /// The sun must be this far from the horizon for a photo to say anything about the clock.
    public static let clearElevation = 8.0

    /// Each label repeats its id, so the prompt reads "- daylight: daylight: …". The prompt wording is
    /// versioned; change it only as a new version.
    static let choices = [
        LocalAIChoice(id: "daylight", label: "daylight: sunlit, or a bright open sky"),
        LocalAIChoice(id: "twilight", label: "twilight: a dusk or dawn sky"),
        LocalAIChoice(id: "night", label: "night: a dark sky, or artificial light outdoors"),
        LocalAIChoice(id: "cannot_tell", label: "cannot tell: indoors with no window, or a close-up"),
    ]

    /// 2: asked with the photo's place and the scenes around it. A reading of 1 stands until asked again.
    public static let version = 2
    /// What the light question may carry: where the photo is and what the photos around it show. Never
    /// its time or the sun: the answer is compared with the sun at the photo's time, so a question that
    /// said where the sun stood would check the clock against itself.
    public static let fields: PhotoContext.Fields = [.position, .places, .neighbours, .neighbourScenes]

    /// The light question, with the photo's context when there is one (time and sun always left out).
    public static func question(image: Data, context: PhotoContext? = nil, fields: PhotoContext.Fields = fields) -> LocalAIQuestion {
        .init(task: task, version: version, question: "What light is in this photo? Judge only the light the image shows.",
            choices: choices, context: context, fields: fields.subtracting([.time, .sun]), images: [image])
    }

    /// The light a reading names, when it names daylight or night.
    static func light(_ reading: LocalAIReading) -> PhotoContext.Sun? {
        guard reading.status == .answered, let choice = reading.verdict?.choice else { return nil }
        return choice == "daylight" ? .daylight : choice == "night" ? .night : nil
    }

    static let indoorScenes: Set<String> = ["indoor", "vehicle", "aircraft_cabin_in_flight", "aircraft_on_ground", "train_or_station", "airport"]

    /// Photos to read: per camera, up to `perCamera` (counting those already read), spread over its
    /// photos whose sun was clearly up or down, outdoor or unread scenes only, none whose time the
    /// owner set (`ownerTimed`; a zone the app assumed is not the owner's).
    public static func candidates(contexts: [UUID: PhotoContext], photos: [TripPhotoMoment], devices: [UUID: String],
                                  scenes: [UUID: String], read: Set<UUID>, ownerTimed: Set<UUID> = [], perCamera: Int = 5) -> [UUID] {
        var byCamera: [String: [TripPhotoMoment]] = [:]
        for photo in photos where photo.time != nil && !ownerTimed.contains(photo.id) {
            byCamera[devices[photo.id] ?? "", default: []].append(photo)
        }
        var chosen: [UUID] = []
        for camera in byCamera.keys.sorted() {
            let all = byCamera[camera]!.sorted { $0.time! < $1.time! }
            let left = perCamera - all.filter { read.contains($0.id) }.count
            guard left > 0 else { continue }
            let pool = all.filter { photo in
                guard !read.contains(photo.id), !(scenes[photo.id].map(indoorScenes.contains) ?? false),
                      let elevation = contexts[photo.id]?.time.sunElevation else { return false }
                return abs(elevation) >= clearElevation
            }
            guard !pool.isEmpty else { continue }
            let count = min(left, pool.count)
            // Evenly spread over the camera's time, the same photos on every run.
            for k in 0..<count { chosen.append(pool[count == 1 ? pool.count / 2 : k * (pool.count - 1) / (count - 1)].id) }
        }
        return chosen
    }

    public struct Flag: Equatable, Sendable {
        public let camera: String
        /// Every photo of that camera on the trip.
        public let photoIDs: Set<UUID>
        public let readable: Int
        public let mismatched: Int
        /// The smallest whole-hour shift that makes every reading fit the sun: a lower bound on how far
        /// the clock is out, not the shift itself.
        public let suggestedHours: Int?
        /// The inferred words for the photo's camera line.
        public var line: String {
            let shift = suggestedHours.map { String(localized: "\(String(describing: abs($0)))시간 이상 ") } ?? ""
            return String(localized: "추정: 시계가 \(String(describing: shift))어긋났을 수 있음(밝기와 해 위치가 \(String(describing: readable))장 중 \(String(describing: mismatched))장 다름)")
        }
    }

    /// Where a flag is shown once: the first day with a photo of that camera, and that day's first such photo.
    public static func place(of flag: Flag, photos: [TripPhotoMoment], days: [TripRecallDay]) -> (day: TripRecallDay, photoID: UUID)? {
        let first = photos.compactMap { moment in moment.time.map { (moment.id, $0) } }
            .filter { flag.photoIDs.contains($0.0) }.min { $0.1 < $1.1 }
        guard let first, let day = days.first(where: { $0.contains(first.1) }) else { return nil }
        return (day, first.0)
    }

    /// Cameras whose readable photos (daylight or night read, sun clear at the time it holds now)
    /// mostly disagree with the sun: three at least, and two in three or more.
    public static func flags(contexts: [UUID: PhotoContext], photos: [TripPhotoMoment], devices: [UUID: String],
                             readings: [LocalAIReading], ownerTimed: Set<UUID> = []) -> [Flag] {
        let moments = Dictionary(photos.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        var byCamera: [String: [(light: PhotoContext.Sun, time: Date, coordinate: GeoCoordinate)]] = [:]
        var retimed = Set<String>()
        for reading in readings {
            guard let id = reading.photoIDs.first, let light = light(reading), moments[id] != nil,
                  let context = contexts[id], let coordinate = context.position.coordinate else { continue }
            let camera = devices[id] ?? ""
            // The owner has set this clock: the owner's answer stands.
            if ownerTimed.contains(id) { retimed.insert(camera); continue }
            byCamera[camera, default: []].append((light, context.time.utc, coordinate))
        }
        func clash(_ light: PhotoContext.Sun, _ elevation: Double) -> Bool {
            light == .daylight ? elevation <= -clearElevation : elevation >= clearElevation
        }
        func fits(_ light: PhotoContext.Sun, _ elevation: Double) -> Bool { light == .daylight ? elevation > 0 : elevation < -6 }
        var result: [Flag] = []
        for camera in byCamera.keys.sorted() where !retimed.contains(camera) {
            let readable = byCamera[camera]!.filter { abs(SunPosition.elevation(at: $0.time, $0.coordinate)) >= clearElevation }
            let mismatched = readable.filter { clash($0.light, SunPosition.elevation(at: $0.time, $0.coordinate)) }.count
            guard readable.count >= 3, mismatched >= 3, mismatched * 3 >= readable.count * 2 else { continue }
            let hours = (1...14).flatMap { [$0, -$0] }.first { shift in
                readable.allSatisfy { fits($0.light, SunPosition.elevation(at: $0.time.addingTimeInterval(Double(shift) * 3_600), $0.coordinate)) }
            }
            let members = Set(photos.filter { devices[$0.id] ?? "" == camera }.map(\.id))
            result.append(.init(camera: camera, photoIDs: members, readable: readable.count, mismatched: mismatched, suggestedHours: hours))
        }
        return result
    }
}

/// The owner's answer to a clock suggestion, one camera of one trip at a time (a camera key such as ""
/// or a phone's model is shared by other trips). Append-only: the latest one stands.
public struct ClockDoubtDecision: Codable, Equatable, Sendable {
    public enum Decision: String, Codable, Sendable { case dismissed, reopened }
    public let tripID: UUID
    public let camera: String
    public let decision: Decision
    public let decidedAt: Date
}

extension LibrarySession {
    /// Reads the light of a few photos per camera of a trip that the check still needs, and keeps
    /// each answer. Nothing is sent when `ask` answers `.notSent` (switch off, no model). Returns how
    /// many were read; stops after three lost answers in a row, or three unsent ones at the start.
    @discardableResult public func readClockLight(workspace: TripWorkspace, days: [TripRecallDay], perCamera: Int = 5,
        ask: @Sendable (LocalAIQuestion) async -> LocalAIAnswer<LocalAIVerdict>) async throws -> Int {
        let ids = Set(workspace.photos.map(\.id))
        let devices = try cameraKeys(ids: ids)
        let readings = try localAIReadings(task: PhotoClockLight.task, photoIDs: ids)
        let read = Set(readings.flatMap(\.photoIDs))
        let contexts = PhotoContext.build(photoIDs: workspace.photos.map(\.id), workspace: workspace, days: days, devices: devices, fields: [.time, .sun])
        let wanted = PhotoClockLight.candidates(contexts: contexts, photos: workspace.photos, devices: devices,
            scenes: try photoScenes(ids: ids), read: read, ownerTimed: try ownerTimedPhotos(workspace.photos), perCamera: perCamera)
        // Then a few read under an older question, asked again: they count until an answer to the current
        // one comes. One asked again whose answer did not come keeps its old answer and is not asked again on its own.
        let askedNow = Set(readings.filter { $0.version == PhotoClockLight.version }.flatMap(\.photoIDs))
        let stale = readings.filter { $0.version != PhotoClockLight.version && !$0.photoIDs.contains(where: askedNow.contains) }
            .sorted { $0.readAt < $1.readAt }.compactMap(\.photoIDs.first).prefix(LocalAIAsk.staleLimit)
        let source = try localAIContextSource(workspace: workspace, days: days, lookup: nil)
        var done = 0, notSent = 0, lost = 0
        for id in wanted + stale {
            try Task.checkCancellation()
            guard let data = thumbnailData(for: id) else { continue }
            let question = PhotoClockLight.question(image: data, context: source.context(id, fields: PhotoClockLight.fields))
            let answer = await ask(question)
            try Task.checkCancellation()
            if case .notSent = answer { notSent += 1; if done == 0, notSent >= 3 { break }; continue }
            if case .answerLost = answer { lost += 1 } else { lost = 0 }
            if let reading = LocalAIReading(answer, task: PhotoClockLight.task, photoIDs: [id], input: question.inputSummary) {
                try recordLocalAIReading(reading); done += 1
            }
            if lost >= Self.lostAnswerLimit { break }
        }
        return done
    }

    /// The cameras of a trip whose kept light readings say the clock is likely off, except those the
    /// owner answered "the clock is right" about (the latest answer stands). Reads only.
    public func clockLightFlags(workspace: TripWorkspace, days: [TripRecallDay]) throws -> [PhotoClockLight.Flag] {
        let ids = Set(workspace.photos.map(\.id))
        let readings = try localAIReadings(task: PhotoClockLight.task, photoIDs: ids)
        guard !readings.isEmpty else { return [] }
        let devices = try cameraKeys(ids: ids)
        let readIDs = readings.compactMap(\.photoIDs.first)
        let contexts = PhotoContext.build(photoIDs: readIDs, workspace: workspace, days: days, devices: devices, fields: [.time, .sun])
        let dismissed = try dismissedClockDoubts(tripID: workspace.revision.trip.id)
        return PhotoClockLight.flags(contexts: contexts, photos: workspace.photos, devices: devices, readings: readings,
            ownerTimed: try ownerTimedPhotos(workspace.photos)).filter { !dismissed.contains($0.camera) }
    }

    static let clockDoubtDecisionKind = "clockDoubtDecision"

    /// The cameras of one trip whose suggestion the owner turned down and has not brought back.
    func dismissedClockDoubts(tripID: UUID) throws -> Set<String> {
        var latest: [String: ClockDoubtDecision.Decision] = [:]
        for record in try database.entities(Self.clockDoubtDecisionKind, as: ClockDoubtDecision.self).sorted(by: { $0.decidedAt < $1.decidedAt })
        where record.tripID == tripID {
            latest[record.camera] = record.decision
        }
        return Set(latest.filter { $0.value == .dismissed }.keys)
    }

    /// "The clock is right": the suggestion for this camera is no longer shown. Kept, never changed;
    /// `reopenClockDoubt` (⌘Z) is a new record.
    public func dismissClockDoubt(camera: String, tripID: UUID) throws {
        try database.insert(ClockDoubtDecision(tripID: tripID, camera: camera, decision: .dismissed, decidedAt: Date()), id: UUID(), kind: Self.clockDoubtDecisionKind)
    }
    public func reopenClockDoubt(camera: String, tripID: UUID) throws {
        try database.insert(ClockDoubtDecision(tripID: tripID, camera: camera, decision: .reopened, decidedAt: Date()), id: UUID(), kind: Self.clockDoubtDecisionKind)
    }

    /// Photos whose current time the owner set (not a zone the app assumed for want of a record).
    func ownerTimedPhotos(_ photos: [TripPhotoMoment]) throws -> Set<UUID> {
        let current = Set(photos.compactMap(\.clockRevisionID))
        guard !current.isEmpty else { return [] }
        let owners = try database.entities("clockRevision", as: ClockRevision.self).filter { current.contains($0.id) && $0.isOwnerCorrection }
        return Set(owners.map(\.photoID))
    }
}

extension ClockRevision {
    /// The owner set this time. Not the owner's: what `LibrarySession.isRuleOwnedClock` gives to the
    /// app's rules (an assumed zone, a withdrawn estimate), and also a received-photo estimate still
    /// standing and a placeholder time set aside, which that rule keeps from being replaced but
    /// which the app wrote all the same.
    public var isOwnerCorrection: Bool {
        guard !LibrarySession.isRuleOwnedClock(self) else { return false }
        return !reason.hasPrefix(LibrarySession.sharedPhotoTimeReason) && !reason.hasPrefix(LibrarySession.placeholderTimeReason)
            && parameters?.isEstimate != true
    }
}
