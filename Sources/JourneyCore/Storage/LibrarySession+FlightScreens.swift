import Foundation

/// The text of an in-flight screen in a photo, read once on this Mac and kept with what was read.
public struct FlightScreenReading: Codable, Equatable, Sendable {
    public let photoID: UUID
    /// The recognised lines, top to bottom, as read: the evidence for `screen`.
    public let lines: [String]
    /// What the lines said about the flight when they were read; nil when they showed no in-flight screen.
    public let screen: FlightScreenText?
    /// The recognizer's revision and languages.
    public let reader: String
    public let readAt: Date
    /// Each line's box (x, y, width, height), where it was kept.
    public var boxes: [[Double]]? = nil
    /// The revision of `FlightScreenText.read` that made `screen`; nil before revisions were kept.
    public var parser: Int? = nil

    /// What the lines say about the flight as `FlightScreenText.read` reads them now: a reading made
    /// by another revision is read again from its kept lines, without reading the image again.
    public var current: FlightScreenText? {
        if parser == FlightScreenText.parserVersion { return screen }
        let shapes = boxes.flatMap { $0.count == lines.count && $0.allSatisfy { $0.count == 4 } ? $0 : nil }
        return FlightScreenText.read(lines.indices.map { index in
            guard let box = shapes?[index] else { return .init(text: lines[index]) }
            return .init(text: lines[index], x: box[0], y: box[1], width: box[2], height: box[3])
        })
    }
}

extension LibrarySession {
    static let flightScreenKind = "flightScreenReading"

    /// The kept readings, by photo.
    public func flightScreenReadings(ids: Set<UUID>? = nil) throws -> [UUID: FlightScreenReading] {
        // Every reading of the library, decoded once while the library stays as it is (a reading counts as a change):
        // opening a trip asks for them twice (the cabin photos and the tickets).
        let all = try remembered(\.flightScreens, key: true, same: ==) {
            var result: [UUID: FlightScreenReading] = [:]
            for reading in try database.entities(Self.flightScreenKind, as: FlightScreenReading.self) { result[reading.photoID] = reading }
            return result
        }
        guard let ids else { return all }
        return all.filter { ids.contains($0.key) }
    }

    /// The photos of a trip whose text may show an in-flight screen and that were not read yet: those
    /// the local model saw in a cabin in flight, and those without a scene or a position that the trip's
    /// placement puts in the air (`PhotoFixFusion.anchoredPlacements`): the hours between two recorded
    /// positions a flight apart are mostly hours on the ground. Earliest first, `limit` at most.
    public func flightScreenPhotosToRead(tripID: UUID, limit: Int = 150) throws -> [UUID] {
        let workspace = try tripWorkspace(tripID: tripID)
        let ids = Set(workspace.photos.map(\.id))
        let read = Set(try flightScreenReadings(ids: ids).keys)
        let scenes = try photoScenes(ids: ids)
        var aloft = Set<UUID>()
        if !flightWindows(workspace).isEmpty {
            let records = Dictionary(try database.photos().filter { ids.contains($0.id) }.map { ($0.id, $0.metadata) }, uniquingKeysWith: { first, _ in first })
            let modes = PhotoFixFusion.FlightModes(infersFlights: !workspace.unusedModes.contains(.flight), grounded: workspace.flightlessDays)
            aloft = Set(PhotoFixFusion.anchoredPlacements(workspace.photos, modes: modes) { records[$0] }.filter(\.value.onFlightPath).keys)
        }
        let wanted = workspace.photos.filter { photo in
            guard !read.contains(photo.id), photo.time != nil else { return false }
            if let scene = scenes[photo.id] { return scene == PhotoSceneContext.cabin }
            return photo.coordinate == nil && aloft.contains(photo.id)
        }
        return wanted.sorted { ($0.time ?? .distantPast) < ($1.time ?? .distantPast) }.prefix(limit).map(\.id)
    }

    /// Reads the text of up to `limit` photos of a trip that may show an in-flight screen
    /// (`flightScreenPhotosToRead`) from their previews, on this Mac, and keeps each reading, an
    /// empty one too, so no photo is read twice. Returns how many photos showed a screen.
    @discardableResult public func readFlightScreens(tripID: UUID, limit: Int = 150) async throws -> Int {
        let wanted = try flightScreenPhotosToRead(tripID: tripID, limit: limit)
        guard !wanted.isEmpty, let configuration = try? NativeOCRRecognizer.currentConfiguration() else { return 0 }
        let reader = "\(NativeOCRConfiguration.version) r\(configuration.revision) \(configuration.languages.joined(separator: ","))"
        // The previews are read several at once, off the library; each is then kept in order below.
        let previews = wanted.compactMap { id in thumbnailData(for: id).map { (id, $0) } }
        let firsts = await withTaskGroup(of: (Int, ScreenReading?).self) { group in
            var next = 0, results = [ScreenReading?](repeating: nil, count: previews.count)
            func start() {
                guard next < previews.count, !Task.isCancelled else { return }
                let (index, image) = (next, previews[next].1)
                group.addTask { (index, await Self.screenText(image, configuration)) }
                next += 1
            }
            for _ in 0..<RoutingTuning.workers { start() }
            while let (index, read) = await group.next() { results[index] = read; start() }
            return results
        }
        // A screen whose times the preview is too small for is read again from the original, when it is at hand.
        let readings = await Self.readAgainFromOriginals(firsts, width: routingWorkers,
            original: { try? self.verifiedAIPhotoImage(photoID: previews[$0].0).2.data },
            read: { await Self.screenText($0, configuration) })
        // What was read before a cancellation is kept, as when the photos were read one by one.
        var found = 0
        for ((id, _), read) in zip(previews, readings) {
            guard let read else { continue }
            let (observations, screen) = (read.lines, read.screen)
            if screen != nil { found += 1 }
            let kept = FlightScreenReading(photoID: id, lines: observations.prefix(60).map { String($0.text.prefix(120)) }, screen: screen,
                reader: reader, readAt: Date(), boxes: observations.prefix(60).map { [$0.x, $0.y, $0.width, $0.height] },
                parser: FlightScreenText.parserVersion)
            // One record per photo, under an id of its own: the photo's id names its scene record.
            let recordID = (try? PhotoEvidenceIdentifier.make("flight-screen-v1:" + id.uuidString)) ?? UUID()
            try database.execute("DELETE FROM entities WHERE kind=? AND id=?", [.text(Self.flightScreenKind), .text(recordID.uuidString)])
            try database.insert(kept, id: recordID, kind: Self.flightScreenKind)
        }
        try Task.checkCancellation()
        return found
    }

    /// What a trip's photos say about its flights for placing photos in the air: those seen in a cabin
    /// in flight (scene or in-flight screen), those seen anywhere else, the landings the screens' time left gives, and the
    /// flights the trip's tickets name (`flightTickets`).
    /// `scenes` is the scene read in each photo (`FlightModes.scenes`).
    public func flightEvidence(tripID: UUID) throws -> (cabin: Set<UUID>, seen: Set<UUID>, scenes: [UUID: String], landings: [Date], tickets: [FlightTicketLeg]) {
        var trace = SnapshotStepTrace("flights")
        let workspace = try tripWorkspace(tripID: tripID)
        trace.step("workspace")
        let ids = Set(workspace.photos.map(\.id))
        let screens = try flightScreenReadings(ids: ids).compactMapValues(\.current)
        trace.step("screen readings \(screens.count)")
        let scenes = try photoScenes(ids: ids)
        trace.step("scenes \(scenes.count)")
        let cabin = Set(scenes.filter { $0.value == PhotoSceneContext.cabin }.keys).union(screens.keys)
        let times = Dictionary(workspace.photos.compactMap { photo in photo.time.map { (photo.id, $0) } }, uniquingKeysWith: { first, _ in first })
        // A local time the photo's own clock shows makes no time left (`FlightScreenText.beside`).
        let landings = try screens.compactMap { id, screen -> Date? in
            let wall = try database.photo(id: id).flatMap { FlightScreenText.wallClock($0.metadata.capturedAt) }?.timeIntervalSince1970
            return times[id].flatMap { time in screen.beside(wall: wall).secondsToLanding.map { time.addingTimeInterval($0) } }
        }
        trace.step("landings")
        let tickets = try flightTickets(tripID: tripID)
        trace.step("tickets")
        return (cabin, Set(scenes.keys).subtracting(cabin), scenes, landings.sorted(), tickets)
    }

    typealias ScreenReading = (lines: [FlightScreenText.Line], screen: FlightScreenText?)

    /// `readings` with each screen whose times were not readable read again from its original, kept when
    /// the second reading shows times (or a time left the first did not). The originals are fetched by
    /// `original` in order, on the caller, `width` at a time, and each such group is read side by side:
    /// at most `width` originals are held at once. Width 1 reads them one at a time, as before.
    static func readAgainFromOriginals(_ readings: [ScreenReading?], width: Int, isolation: isolated (any Actor)? = #isolation,
        original: (Int) -> Data?, read: @escaping @Sendable (Data) async -> ScreenReading?) async -> [ScreenReading?] {
        var result = readings
        let wanted = readings.indices.filter { readings[$0]?.screen?.localTimes.isEmpty == true }
        let width = max(1, width)
        for start in stride(from: 0, to: wanted.count, by: width) {
            let group = wanted[start..<min(wanted.count, start + width)].compactMap { index in original(index).map { (index, $0) } }
            let again = await withTaskGroup(of: (Int, ScreenReading?).self) { tasks in
                for (slot, (_, image)) in group.enumerated() { tasks.addTask { (slot, await read(image)) } }
                var values = [ScreenReading?](repeating: nil, count: group.count)
                for await (slot, value) in tasks { values[slot] = value }
                return values
            }
            for ((index, _), value) in zip(group, again) {
                guard let screen = readings[index]?.screen, let value, let more = value.screen,
                      !more.localTimes.isEmpty || (screen.remaining == nil && more.remaining != nil) else { continue }
                result[index] = value
            }
        }
        return result
    }

    /// The lines an image shows, top to bottom, and the in-flight screen they make, if any.
    private static func screenText(_ image: Data, _ configuration: NativeOCRConfiguration) async -> ScreenReading? {
        guard let reading = try? await NativeOCRRecognizer.recognize(image, configuration: configuration) else { return nil }
        // Top to bottom, then left to right: the order a screen is read in.
        let observations = reading.observations.sorted { abs($0.y - $1.y) > 0.01 ? $0.y > $1.y : $0.x < $1.x }
        let lines = observations.map { FlightScreenText.Line(text: $0.text, x: $0.x, y: $0.y, width: $0.width, height: $0.height) }
        return (lines, FlightScreenText.read(lines))
    }

    /// The windows between a trip's recorded positions a flight apart, with the photos' times as they stand.
    func flightWindows(_ workspace: TripWorkspace) -> [DateInterval] {
        let fixes = workspace.photos.compactMap { photo -> RecallConnectorBuilder.Point? in
            guard photo.locationBasis == .embedded, let time = photo.time, let coordinate = photo.coordinate, !coordinate.isNullIsland else { return nil }
            return .init(time: time, coordinate: coordinate)
        }.sorted { $0.time < $1.time }
        return zip(fixes, fixes.dropFirst()).filter { RecallConnectorBuilder.isPlausibleFlight($0, $1) }.map { DateInterval(start: $0.time, end: $1.time) }
    }

    /// Photos taken during a trip's flights whose scene decides where its flights' clocks changed and
    /// that the photos around them contradict, or that have none: in a flight window, one seen in a cabin
    /// in flight within `burstSeconds` on its camera's clock of one seen anywhere else, or the other way
    /// round, and one never read. Each earliest first.
    func flightSceneDoubts(workspace: TripWorkspace) throws -> (contradicted: [UUID], unread: [UUID]) {
        let windows = flightWindows(workspace)
        guard !windows.isEmpty else { return ([], []) }
        let ids = Set(workspace.photos.map(\.id))
        let scenes = try photoScenes(ids: ids)
        let records = Dictionary(try database.photos().filter { ids.contains($0.id) }.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        let inFlight = workspace.photos.filter { photo in photo.time.map { time in windows.contains { $0.contains(time) } } ?? false }
            .sorted { ($0.time ?? .distantPast) < ($1.time ?? .distantPast) }
        var byCamera: [String: [(id: UUID, wall: Date)]] = [:]
        for photo in inFlight {
            guard let clock = FlightScreenText.wallClock(records[photo.id]?.metadata.capturedAt) else { continue }
            byCamera[records[photo.id]?.metadata.camera ?? "", default: []].append((photo.id, clock))
        }
        var clashing = Set<UUID>()
        for camera in byCamera.keys {
            let photos = byCamera[camera]!.sorted { $0.wall < $1.wall }
            for (index, photo) in photos.enumerated() {
                guard let scene = scenes[photo.id] else { continue }
                var other = index - 1
                while other >= 0, photo.wall.timeIntervalSince(photos[other].wall) <= Self.burstSeconds {
                    if let near = scenes[photos[other].id], (near == PhotoSceneContext.cabin) != (scene == PhotoSceneContext.cabin) {
                        clashing.insert(photo.id); clashing.insert(photos[other].id)
                    }
                    other -= 1
                }
            }
        }
        return (inFlight.map(\.id).filter(clashing.contains), inFlight.map(\.id).filter { scenes[$0] == nil })
    }

    /// `flightSceneDoubts` not yet asked with context: those the photos around them contradict first.
    func flightScenesToReread(workspace: TripWorkspace, limit: Int) throws -> [UUID] {
        let doubts = try flightSceneDoubts(workspace: workspace)
        let asked = try scenesAskedCurrently()
        return Array((doubts.contradicted + doubts.unread).filter { !asked.contains($0) }.prefix(limit))
    }

    /// Asks the local model what light it sees in a trip's flight photos that the photos around them
    /// contradict (`flightSceneDoubts`), `limit` at most, so the sun can tell a photo taken in the air
    /// at night from one taken on the ground by day. Each answer is kept; nothing is sent when `ask`
    /// answers `.notSent`. Returns how many were read.
    @discardableResult public func readFlightLight(workspace: TripWorkspace, limit: Int = 20, ask: LocalAIAsker) async throws -> Int {
        let read = try answeredCurrently(task: PhotoClockLight.task, version: PhotoClockLight.version)
        let wanted = try flightSceneDoubts(workspace: workspace).contradicted.filter { !read.contains($0) }.prefix(limit)
        guard !wanted.isEmpty else { return 0 }
        let source = try localAIContextSource(workspace: workspace, days: [], lookup: nil)
        var done = 0, notSent = 0
        for id in wanted {
            try Task.checkCancellation()
            guard let data = thumbnailData(for: id) else { continue }
            let question = PhotoClockLight.question(image: data, context: source.context(id, fields: PhotoClockLight.fields))
            let answer = await ask(question)
            try Task.checkCancellation()
            if case .notSent = answer { notSent += 1; if done == 0, notSent >= 3 { break }; continue }
            if let reading = LocalAIReading(answer, task: PhotoClockLight.task, photoIDs: [id], input: question.inputSummary) {
                try recordLocalAIReading(reading); done += 1
            }
        }
        return done
    }
    /// Photos this close on one camera's clock were taken at one place, unless the clock was set back between them.
    static let burstSeconds = 300.0

    /// Reads again, with the context the app computed, the scenes of a trip's flight photos that the
    /// photos around them contradict or that were never read (`flightScenesToReread`, `limit` at most),
    /// and keeps each new scene in place of the old one; the cabin is not offered where the context
    /// rules it out. Answers lost or unreadable are kept as readings and leave the old scene. Nothing is
    /// read when `ask` answers `.notSent` (switch off, no model).
    @discardableResult public func rereadFlightScenes(workspace: TripWorkspace, days: [TripRecallDay], places: OfflinePlaceStore?,
        limit: Int = 40, ask: LocalAIAsker) async throws -> (read: Int, unanswered: Int) {
        let wanted = try flightScenesToReread(workspace: workspace, limit: limit)
        guard !wanted.isEmpty else { return (0, 0) }
        return try await rereadScenes(wanted, source: try localAIContextSource(workspace: workspace, days: days, places: places), ask: ask)
    }
}
