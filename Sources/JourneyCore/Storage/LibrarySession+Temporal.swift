import Foundation
import Crypto

extension LibrarySession {
    /// Decoding the whole library's evidence is most of a trip workspace's cost. The decoded state is
    /// kept by the routing memo and used again while the library is unchanged (`remembered`).
    func temporalSnapshot(includePhotoGPS: Bool = false) throws -> TemporalSnapshot {
        try remembered(includePhotoGPS ? \.temporalWithPhotos : \.temporal, key: includePhotoGPS, ignoringReadings: true, same: ==) {
            try readTemporalSnapshot(includePhotoGPS: includePhotoGPS)
        }
    }

    /// What a trip's workspace reads: the evidence with photo positions, but the points only of the sources the trip names (the
    /// other sources' points are never looked at there, and a big library's photo positions are most of its rows).
    func temporalSnapshot(tripSources: Set<UUID>) throws -> TemporalSnapshot {
        try remembered(\.tripTemporal, key: tripSources, ignoringReadings: true, same: ==) {
            try readTemporalSnapshot(includePhotoGPS: true, pointSources: tripSources)
        }
    }

    /// The evidence sources alone, with photo evidence (what a check of a name or id needs).
    func evidenceSourceRecords() throws -> [EvidenceSource] { try database.entities("evidenceSource", as: EvidenceSource.self) }

    private func readTemporalSnapshot(includePhotoGPS: Bool, pointSources: Set<UUID>? = nil) throws -> TemporalSnapshot {
        var trace = SnapshotStepTrace("temporal")
        let sources = try database.entities("evidenceSource", as: EvidenceSource.self)
        trace.step("sources \(sources.count)")
        let managedIDs = Set(sources.filter { $0.kind.isPhotoEvidence }.map(\.id)), known = Set(sources.map(\.id))
        // A reviewed position rests on the points of the source its estimate names, whichever trip holds that source.
        let locations = try database.entities("locationRevision", as: PhotoLocationRevision.self)
        trace.step("location revisions \(locations.count)")
        let allPoints = try pointSources.map { wanted in
            try database.trackPoints(onlySources: wanted.union(locations.compactMap { $0.estimate?.sourceID }).intersection(known))
        } ?? (includePhotoGPS ? try database.trackPoints()
            // Only the points of the other sources are kept below (a point of an unknown source is dropped), so those sources are asked
            // for by name: the index on the source finds their few rows, where "every source but the photos'" read the whole table.
            : try database.trackPoints(onlySources: known.subtracting(managedIDs)))
        trace.step("track points \(allPoints.count)")
        // A point whose source record could not be read has no source to say what it is; it is left out with it.
        let points = allPoints.filter { known.contains($0.sourceID) && (includePhotoGPS || (!managedIDs.contains($0.sourceID) && !$0.origin.isPhotoEvidence)) }
        trace.step("point filter \(points.count)")
        let clocks = try database.entities("clockRevision", as: ClockRevision.self)
        trace.step("clock revisions \(clocks.count)")
        let intervals = try database.entities("semanticInterval", as: SemanticInterval.self)
        trace.step("intervals \(intervals.count)")
        return TemporalSnapshot(sources: sources.filter { includePhotoGPS || !$0.kind.isPhotoEvidence },
            points: points, clockRevisions: clocks, locationRevisions: locations, intervals: intervals)
    }

    /// Explicit upgrade of retained raw Timeline data; existing point IDs and corrections stay intact.
    @discardableResult public func readSemanticIntervals(sourceID: UUID) throws -> Int {
        let snapshot = try temporalSnapshot()
        guard let source = snapshot.sources.first(where: { $0.id == sourceID }), source.kind == .googleTimeline,
              let data = try rawEvidence(sourceID: sourceID) else { throw LibraryError.temporal(String(localized: "이미 가져온 Google 타임라인 자료를 선택하세요.")) }
        let parsed = try EvidenceImporter.parse(data, kind: source.kind, title: source.title, sourceID: sourceID)
        guard parsed.source.contentDigest == source.contentDigest else { throw LibraryError.temporal(String(localized: "보관한 자료의 확인값(SHA-256)이 가져올 때의 원본과 일치하지 않습니다. 확인된 보관함 백업을 열어주세요.")) }
        let existing = Set(snapshot.intervals.filter { $0.sourceID == sourceID }.map(\.sourcePath))
        let additions = parsed.intervals.filter { !existing.contains($0.sourcePath) }
        try database.execute("BEGIN IMMEDIATE")
        do {
            for interval in additions { try database.insert(interval, id: interval.id, kind: "semanticInterval") }
            try database.execute("COMMIT")
        } catch { try? database.execute("ROLLBACK"); throw error }
        return additions.count
    }

    public func importEvidence(at file: URL) throws -> EvidenceSource {
        let access = ScopedAccess(file)
        defer { withExtendedLifetime(access) {} }
        let before = try FileFingerprint.read(file)
        guard before.bytes > 0, before.bytes <= 64 * 1024 * 1024 else { throw LibraryError.temporal(String(localized: "빈 파일은 가져올 수 없습니다. 64MiB 이하의 위치 자료를 선택하세요.")) }
        let kind: EvidenceKind
        switch file.pathExtension.lowercased() {
        case "gpx": kind = .gpx
        case "json": kind = .googleTimeline
        default: throw LibraryError.temporal(String(localized: "GPX 경로 파일이나 Google 타임라인에서 내보낸 JSON 파일을 선택하세요."))
        }
        let imported = try EvidenceImporter.parse(Data(contentsOf: file), kind: kind, title: file.lastPathComponent)
        guard try FileFingerprint.read(file) == before else { throw LibraryError.temporal(String(localized: "읽는 도중 위치 자료가 변경됐습니다. 파일 내보내기가 끝나면 다시 시도하세요.")) }
        if let existing = try database.entities("evidenceSource", as: EvidenceSource.self).first(where: { $0.contentDigest == imported.source.contentDigest }) { return existing }
        try database.insert(imported)
        return imported.source
    }

    public func rawEvidence(sourceID: UUID) throws -> Data? {
        guard let data = try database.rows("SELECT bytes FROM evidence_raw WHERE source_id=?", [.text(sourceID.uuidString)]).first else { return nil }
        guard let source = try database.entities("evidenceSource", as: EvidenceSource.self).first(where: { $0.id == sourceID }) else {
            throw LibraryError.temporal(String(localized: "보관한 자료의 확인값(SHA-256)이 가져올 때의 원본과 일치하지 않습니다. 확인된 보관함 백업을 열어주세요."))
        }
        return try checkedRawEvidence(data, of: source)
    }
    /// The retained bytes of this source row, checked against that row's own SHA-256: the caller's
    /// check (and anything it keys on the row) and the bytes then agree on one row.
    func rawEvidence(of source: EvidenceSource) throws -> Data? {
        guard let data = try database.rows("SELECT bytes FROM evidence_raw WHERE source_id=?", [.text(source.id.uuidString)]).first else { return nil }
        return try checkedRawEvidence(data, of: source)
    }
    private func checkedRawEvidence(_ data: Data, of source: EvidenceSource) throws -> Data {
        let digest = SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
        guard digest == source.contentDigest else {
            throw LibraryError.temporal(String(localized: "보관한 자료의 확인값(SHA-256)이 가져올 때의 원본과 일치하지 않습니다. 확인된 보관함 백업을 열어주세요."))
        }
        return data
    }

    /// Older cameras and phones record a wall-clock time with no UTC offset, so such a photo has no
    /// place on a trip's timeline until the zone its clock was set to is known. That zone belongs to
    /// the device, not the trip: each camera's clock is read as a sequence of zones that changes only
    /// when the clock is reset (`DeviceClockZones`), from the photos' own GPS times (UTC), the zones of
    /// where a device that follows the network took them, the traveller's route at the moment each
    /// zone gives, and the order the device took its photos in. The trip's own zone decides only what
    /// nothing else does. Each result is an ordinary, reversible clock revision that says which
    /// evidence chose it; photos with an embedded offset or a correction the owner made are left alone,
    /// and their clocks count as evidence. A zone the rule gave before stays unless evidence moves it,
    /// except one that was only a zone the trip no longer has: those photos take the trip's new zone.
    /// Returns how many photos were given a new reading.
    @discardableResult public func assumeTripTimeZoneForUnzonedPhotos(tripID: UUID) throws -> Int {
        let tripRevisions = try database.entities("tripRevision", as: TripRevision.self).filter { $0.trip.id == tripID }
        guard let trip = tripRevisions.last?.trip else { return 0 }
        // The zones the trip had before: a reading named after one of them was that zone, not the clock's.
        let formerTripZoneIDs = Set(tripRevisions.map(\.trip.timeZoneID)).subtracting([trip.timeZoneID])
        let members = Set(trip.photoIDs)
        // A time a tool stamped when the photo was saved is set aside first: it settles no zone, its own or another photo's.
        try setAsidePlaceholderTimes(tripID: tripID)
        var latest: [UUID: ClockRevision] = [:]
        for revision in try database.entities("clockRevision", as: ClockRevision.self) { latest[revision.photoID] = revision }
        // With a clock record or the trip unreadable this pass could undo a zone the owner set: it waits.
        guard !database.leftOutRows(of: "clockRevision", "tripRevision") else { return 0 }
        let everyPhoto = try database.photos().filter { members.contains($0.id) }
        let placeholders = try placeholderTimePhotoIDs(in: trip, photos: everyPhoto)
        let photos = everyPhoto.filter { !placeholders.contains($0.id) }
        // Taken in a cabin in flight, as the local model saw it or an in-flight screen in it shows.
        let ids = Set(photos.map(\.id))
        let scenes = try photoScenes(ids: ids)
        let cabin = Set(scenes.filter { $0.value == PhotoSceneContext.cabin }.keys)
        let screens = try flightScreenReadings(ids: ids).compactMapValues(\.current)
        // The light the local model saw, where it was asked (`PhotoClockLight`): daylight or night.
        var daylight: [UUID: Bool] = [:]
        for reading in try localAIReadings(task: PhotoClockLight.task, photoIDs: ids) {
            if let id = reading.photoIDs.first, let sun = PhotoClockLight.light(reading) { daylight[id] = sun == .daylight }
        }
        let inputs = Self.clockZoneInputs(photos, ClockZoneFacts(latest: latest, formerTripZoneIDs: formerTripZoneIDs,
            tripZoneID: trip.timeZoneID, scenes: scenes, cabin: cabin, screens: screens, light: daylight))
        let given = Set(inputs.map(\.id))
        let byID = Dictionary(photos.filter { given.contains($0.id) }.map { ($0.id, $0) }, uniquingKeysWith: { _, last in last })
        // The trip's recorded tracks: positions at known UTC moments, one per five minutes is enough.
        let sources = Set(trip.evidenceSourceIDs)
        let tracks = sources.isEmpty ? [] : Self.clockZoneTracks(try database.trackPoints(), sources: sources, start: trip.start, end: trip.end)
        let boundaries = placeTimeZones
        let lookup: @Sendable (GeoCoordinate) -> [String] = { point in
            boundaries?(point) ?? LocationTimeZone.identifier(near: point).map { [$0] } ?? []
        }
        let decisions = DeviceClockZones.decide(photos: inputs, tracks: tracks, tripZoneID: trip.timeZoneID, placeZones: lookup)
        var groups: [AssumedZoneReading: [UUID]] = [:]
        let decided = Array(decisions)
        let readings = Self.assumedZoneReadings(decided, byID: byID, latest: latest)
        for ((id, _), reading) in zip(decided, readings) {
            if let reading { groups[reading, default: []].append(id) }
        }
        // A pass that rereads many clocks at once can move a whole trip: the database as it was is kept first.
        if !groups.isEmpty { snapshotBeforeAutomaticRewrite("clock zones") }
        for reading in groups.keys.sorted(by: { $0.zone == $1.zone ? $0.reason < $1.reason : $0.zone < $1.zone }) {
            try correctClock(photoIDs: groups[reading]!, parameters: ClockParameters(timeZoneID: reading.zone), reason: reading.reason)
        }
        return groups.values.reduce(0) { $0 + $1.count }
    }
    static let assumedZoneReason = "사진에 시간대 기록이 없어"

    /// The positions of the trip's recorded tracks at known UTC moments, one per source per five
    /// minutes, in the track's order. A long track's points are sorted out a part at a time side by
    /// side; the five minutes are then kept in turn over what was found, as one pass would.
    static func clockZoneTracks(_ points: [TrackObservation], sources: Set<UUID>, start: Date, end: Date,
                                width: Int = RoutingTuning.workers) -> [DeviceClockZones.Track] {
        var tracks: [DeviceClockZones.Track] = [], lastKept: [UUID: Date] = [:]
        func keep(_ point: TrackObservation) {
            if let kept = lastKept[point.sourceID], point.timestamp.timeIntervalSince(kept) < 300 { return }
            lastKept[point.sourceID] = point.timestamp
            tracks.append(.init(time: point.timestamp.timeIntervalSince1970, position: point.coordinate))
        }
        let parts = Database.decodingParts(points.count, perPart: 2048)
        guard width > 1, parts.count > 1 else {
            for point in points where sources.contains(point.sourceID) && point.origin.isTrackEvidence
                && (point.accuracyMeters ?? 0) <= TripAnalyzer.maximumRouteAnchorUncertaintyMeters
                && point.timestamp >= start.addingTimeInterval(-86_400) && point.timestamp <= end.addingTimeInterval(86_400) {
                keep(point)
            }
            return tracks
        }
        let from = start.addingTimeInterval(-86_400), to = end.addingTimeInterval(86_400)
        func counts(_ point: TrackObservation) -> Bool {
            sources.contains(point.sourceID) && point.origin.isTrackEvidence
                && (point.accuracyMeters ?? 0) <= TripAnalyzer.maximumRouteAnchorUncertaintyMeters
                && point.timestamp >= from && point.timestamp <= to
        }
        // Nothing here throws and the caller's cancellation was never looked at, so the map always finishes.
        let found = (try? ParallelWork.orderedMap(parts, width: width, observesTask: false) { range in
            range.filter { counts(points[$0]) }
        }) ?? [points.indices.filter { counts(points[$0]) }]
        for indices in found { for index in indices { keep(points[index]) } }
        if RoutingTuning.verifies {
            precondition(clockZoneTracks(points, sources: sources, start: start, end: end, width: 1).elementsEqual(tracks) {
                $0.time == $1.time && $0.position == $1.position
            }, "track positions sorted out in parts differ from one pass")
        }
        return tracks
    }

    struct AssumedZoneReading: Hashable { let zone: String; let reason: String }
    struct ClockZoneFacts {
        let latest: [UUID: ClockRevision], formerTripZoneIDs: Set<String>, tripZoneID: String
        let scenes: [UUID: String], cabin: Set<UUID>, screens: [UUID: FlightScreenText], light: [UUID: Bool]
    }

    /// A camera's wall-clock text in seconds; each part of the photos read side by side has its own formatter.
    static func wallReader() -> (String?) -> Double? {
        let wall = DateFormatter()
        wall.locale = Locale(identifier: "en_US_POSIX"); wall.timeZone = .gmt; wall.dateFormat = "yyyy:MM:dd HH:mm:ss"
        func formatted(_ text: String) -> Double? { wall.date(from: String(text.prefix(19)))?.timeIntervalSince1970 }
        // Counted from the digits: a formatter reads under a lock all formatters share, so the parts
        // side by side would wait on one another. Before 1600 the formatter's calendar is not the
        // proleptic Gregorian one, so those are read by the formatter as before.
        return { text in
            guard let text, PhotoMetadata.captureDay(text) != nil else { return nil }
            guard let seconds = PhotoMetadata.gregorianSeconds(text) else { return formatted(text) }
            if RoutingTuning.verifies { precondition(formatted(text) == seconds, "wall time counted differently from the formatter") }
            return seconds
        }
    }


    /// The photos as `DeviceClockZones` reads them, in the photos' order, read a part at a time side by side.
    static func clockZoneInputs(_ photos: [PhotoRecord], _ facts: ClockZoneFacts) -> [DeviceClockZones.Photo] {
        func input(_ photo: PhotoRecord, _ wallSeconds: (String?) -> Double?) -> DeviceClockZones.Photo? {
            guard let time = wallSeconds(photo.metadata.capturedAt) else { return nil }
            let current = facts.latest[photo.id], parameters = current?.parameters
            // A time stated or estimated instead of the clock's says nothing about the clock.
            if parameters?.reportedCaptureTime != nil || parameters?.estimatedCaptureTime != nil || parameters?.setsRecordedTimeAside == true { return nil }
            let embedded = CameraClock.offsetZone(photo.metadata.timezoneOffset)?.secondsFromGMT()
            let decides = embedded == nil && isRuleOwnedClock(current)
            // The clock as given (embedded, as the owner set it, or as this rule read it before), to the quarter hour.
            func offset(_ parameters: ClockParameters?) -> Int? {
                guard let corrected = (try? CameraClock.resolve(photo.metadata, parameters: parameters))?.corrected else { return nil }
                let difference = time - corrected.timeIntervalSince1970, quarter = (difference / 900).rounded() * 900
                return abs(difference - quarter) <= 120 ? Int(quarter) : nil
            }
            var fixed: Int? = nil, previous: Int? = nil
            if !decides {
                guard let known = offset(isRuleOwnedClock(current) ? nil : parameters) else { return nil }
                fixed = known
            } else if let zone = parameters?.timeZoneID, !facts.formerTripZoneIDs.contains(zone),
                      zone == facts.tripZoneID || current.map(readsTripZone) != true {
                // An earlier reading that was only a zone the trip no longer has is no reading of the
                // clock: when the owner changes the trip's zone, such photos take the new one.
                previous = offset(parameters)
            }
            let position = photo.metadata.latitude.flatMap { latitude in
                photo.metadata.longitude.flatMap { try? GeoCoordinate(latitude: latitude, longitude: $0) } }
            let gps = photo.metadata.gpsTimestamp.flatMap { $0.isEmpty ? nil : wallSeconds($0) }
            let screen = facts.screens[photo.id], aboard = facts.cabin.contains(photo.id)
            return DeviceClockZones.Photo(id: photo.id, device: photo.metadata.camera, order: photo.relativePath, wall: time,
                fixedOffset: fixed, gpsUTC: gps, position: position, errorMeters: photo.metadata.horizontalPositioningErrorMeters, decides: decides,
                previousOffset: previous, aboard: aboard, ground: facts.scenes[photo.id] != nil && !aboard, screen: screen != nil,
                screenLocalTimes: screen?.localTimes ?? [], screenRemaining: screen?.beside(wall: time).secondsToLanding,
                daylight: facts.light[photo.id])
        }
        let parts = (try? ParallelWork.orderedMap(Database.decodingParts(photos.count, perPart: 64), observesTask: false) { range in
            let wallSeconds = wallReader()
            return photos[range].compactMap { input($0, wallSeconds) }
        }) ?? [photos.compactMap { input($0, wallReader()) }]
        return parts.flatMap { $0 }
    }

    /// The zone each decision gives its photo, in the decisions' order; nil where it gives no new reading.
    static func assumedZoneReadings(_ decided: [(key: UUID, value: DeviceClockZones.Decision)], byID: [UUID: PhotoRecord],
        latest: [UUID: ClockRevision]) -> [AssumedZoneReading?] {
        func reading(_ id: UUID, _ decision: DeviceClockZones.Decision, _ wallSeconds: (String?) -> Double?) -> AssumedZoneReading? {
            guard let photo = byID[id] else { return nil }
            // A zone whose rules have no such wall time (a daylight-saving gap) is read by its fixed offset.
            var zone = decision.zoneID
            func reads(_ zone: String) -> Bool {
                guard let corrected = (try? CameraClock.resolve(photo.metadata, parameters: ClockParameters(timeZoneID: zone)))?.corrected,
                      let time = wallSeconds(photo.metadata.capturedAt) else { return false }
                return Int(time - corrected.timeIntervalSince1970) == decision.offset
            }
            if !reads(zone) { zone = DeviceClockZones.fixedZoneID(offset: decision.offset) }
            guard reads(zone) else { return nil }
            let at = wallSeconds(photo.metadata.capturedAt).map { Date(timeIntervalSince1970: $0 - Double(decision.offset)) } ?? Date()
            let reading = AssumedZoneReading(zone: zone, reason: assumedZoneReason(decision.evidence, zone: zone, at: at))
            let current = latest[id]
            guard current?.parameters?.timeZoneID != zone || current?.reason != reading.reason else { return nil }
            return reading
        }
        let parts = (try? ParallelWork.orderedMap(Database.decodingParts(decided.count, perPart: 64), observesTask: false) { range in
            let wallSeconds = wallReader()
            return decided[range].map { reading($0.key, $0.value, wallSeconds) }
        }) ?? [decided.map { reading($0.key, $0.value, wallReader()) }]
        return parts.flatMap { $0 }
    }

    /// Whether a rule reading gave the photo the trip's zone for want of other evidence (this rule's
    /// `.tripZone` reason, or the older rule's that named the trip's zone).
    static func readsTripZone(_ revision: ClockRevision) -> Bool {
        revision.reason.hasPrefix(assumedZoneReason)
            && (revision.reason.contains("다른 근거를 찾지 못해 여행 시간대") || revision.reason.contains("여행 시간대("))
    }

    /// One short sentence saying which evidence chose the zone.
    static func assumedZoneReason(_ evidence: DeviceClockZones.Evidence, zone: String, at date: Date) -> String {
        let name = TimeZoneDisplay.name(zone, at: date)
        let body: String
        switch evidence {
        case .gpsTime: body = "GPS 시각(UTC)에 맞춰 \(name)의 시각으로 읽었습니다."
        case .place: body = "촬영 위치의 시간대 \(name)의 시각으로 읽었습니다."
        case .route: body = "앞뒤 경로가 이어지는 \(name)의 시각으로 읽었습니다."
        case .device: body = "같은 카메라의 앞뒤 사진과 같은 \(name)의 시각으로 읽었습니다."
        case .tripZone: body = "다른 근거를 찾지 못해 여행 시간대 \(name)의 시각으로 읽었습니다."
        case .previous: body = "다른 근거를 찾지 못해 앞서 읽은 \(name)의 시각을 그대로 둡니다."
        case .aboard: body = "비행 중에 찍혀 이륙 전 같은 기기의 \(name) 시각으로 읽었습니다."
        case .screen: body = "기내 화면의 도착지 현지 시각에 맞춰 \(name)의 시각으로 읽었습니다."
        case .landed: body = "비행기가 내린 뒤 도착지 \(name)의 시각으로 읽었습니다."
        }
        return assumedZoneReason + " " + body
    }

    @discardableResult public func correctClock(photoIDs: [UUID], parameters: ClockParameters?, reason: String) throws -> [ClockRevision] {
        let photos = try database.photos()
        let wanted = Set(photoIDs)
        let targets = photos.filter { wanted.contains($0.id) }
        guard parameters?.reportedCaptureTime == nil || Set(photoIDs).count == 1 else {
            throw LibraryError.temporal(String(localized: "촬영 시각 직접 지정은 한 사진씩 저장하세요. 여러 사진에 같은 시각을 자동으로 부여하지 않습니다."))
        }
        guard targets.count == Set(photoIDs).count, !targets.isEmpty, !reason.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            throw LibraryError.temporal(String(localized: "보관함의 사진을 선택하고 촬영 시각을 바꾸려는 근거를 적으세요."))
        }
        var latest: [UUID: UUID] = [:]
        for revision in try database.entities("clockRevision", as: ClockRevision.self) where wanted.contains(revision.photoID) { latest[revision.photoID] = revision.id }
        var revisions: [ClockRevision] = []
        for photo in targets {
            let resolution = try CameraClock.resolve(photo.metadata, parameters: parameters)
            // Setting a stamped time aside again (from the history) leaves the photo without a time on purpose.
            guard parameters == nil || parameters?.setsRecordedTimeAside == true || resolution.corrected != nil else { throw LibraryError.temporal(String(localized: "\(String(describing: photo.filename))에는 보정할 수 있는 촬영 시각이 없습니다. 이 사진은 촬영 시각을 직접 지정하세요.")) }
            revisions.append(ClockRevision(id: UUID(), photoID: photo.id, parameters: parameters, createdAt: Date(), reason: reason,
                supersedesID: latest[photo.id]))
        }
        try database.execute("BEGIN IMMEDIATE")
        do {
            for revision in revisions { try database.insert(revision, id: revision.id, kind: "clockRevision") }
            try database.execute("COMMIT")
        } catch { try? database.execute("ROLLBACK"); throw error }
        return revisions
    }

    public func proposeGeotag(photoID: UUID, sourceID: UUID, maximumGap: TimeInterval = 600, maximumSpeed: Double = 70) throws -> GeotagProposal {
        guard let photo = try database.photo(id: photoID) else { throw LibraryError.temporal(String(localized: "보관함에서 사진을 찾을 수 없습니다.")) }
        let snapshot = try temporalSnapshot()
        guard let time = try CameraClock.resolve(photo.metadata, parameters: snapshot.clockParameters(for: photoID)).corrected else {
            throw LibraryError.temporal(String(localized: "위치를 추정하려면 먼저 카메라의 촬영 시간대를 지정하세요."))
        }
        let points = snapshot.points.filter { $0.sourceID == sourceID }
        var verifiedSources = Set<UUID>()
        try verifyRoutingTrackSupport(points,verified:&verifiedSources)
        guard let estimate = GeotagInterpolator.estimate(at: time, points: points, maximumGap: maximumGap, maximumSpeed: maximumSpeed) else {
            throw LibraryError.noSupportingTrack
        }
        return GeotagProposal(photoID: photoID, correctedTime: time, clockRevisionID: snapshot.clockRevision(for: photoID)?.id, estimate: estimate)
    }

    public func acceptGeotag(_ proposal: GeotagProposal) throws {
        try database.execute("BEGIN IMMEDIATE")
        do {
            let revision = try prepareGeotagRevisions([proposal])[0]
            try Task.checkCancellation()
            try database.insert(revision, id: revision.id, kind: "locationRevision")
            try database.execute("COMMIT")
        } catch { try? database.execute("ROLLBACK"); throw error }
    }

    public func restoreEmbeddedLocation(photoID: UUID) throws {
        guard try (database.photo(id: photoID) != nil) else { throw LibraryError.temporal(String(localized: "보관함에서 사진을 찾을 수 없습니다.")) }
        let snapshot = try temporalSnapshot()
        let revision = PhotoLocationRevision(id: UUID(), photoID: photoID, estimate: nil, correctedTime: nil,
            clockRevisionID: snapshot.clockRevision(for: photoID)?.id, createdAt: Date(), reason: "User restored embedded location",
            supersedesID: snapshot.locationRevision(for: photoID)?.id)
        try database.insert(revision, id: revision.id, kind: "locationRevision")
    }
}

/// Times the steps of reading the library when TRAILBACK_SNAPSHOT_TRACE is set (ms, on standard error).
struct SnapshotStepTrace {
    private static let on = ProcessInfo.processInfo.environment["TRAILBACK_SNAPSHOT_TRACE"] != nil
    private let label: String
    private var at = DispatchTime.now().uptimeNanoseconds
    init(_ label: String) { self.label = label }
    mutating func step(_ name: String) {
        guard Self.on else { return }
        let now = DispatchTime.now().uptimeNanoseconds
        FileHandle.standardError.write(Data("snapshot.\(label) \(name) \(Int((Double(now - at) / 1e6).rounded())) ms\n".utf8)); at = now
        for line in FastRowFallbacks.take() { FileHandle.standardError.write(Data("snapshot.\(label) \(name): \(line)\n".utf8)) }
    }
}
