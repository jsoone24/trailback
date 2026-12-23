import Foundation

extension LibrarySession {
    /// Per-batch/snapshot cache only: an actor-isolated call cannot interleave library mutations.
    /// With more than one source to check, their retained originals are read in turn on the library's
    /// connection a window of `width` at a time, each window parsed and compared side by side before
    /// the next is read; the sources are taken in the same order
    /// as one at a time, the same error is thrown for the first that fails, and `verified` holds the
    /// sources before it.
    func verifyRoutingTrackSupport(_ points:[TrackObservation], verified:inout Set<UUID>, width: Int = RoutingTuning.workers) throws {
        let pending = Set(points.map(\.sourceID)).subtracting(verified)
        guard !pending.isEmpty else { return }
        try verifyRoutingTrackSources(Array(pending), verified: &verified, width: width)
    }

    /// The sources in `order` (the order of the set of pending sources, as one at a time took them).
    func verifyRoutingTrackSources(_ order:[UUID], verified:inout Set<UUID>, width: Int) throws {
        guard width > 1, order.count > 1 else { return try verifyRoutingTrackSupportInTurn(order, verified: &verified) }
        let before = verified
        var failure: Error? = nil
        do { try verifyRoutingTrackSupportSideBySide(order, verified: &verified, width: width) } catch { failure = error }
        if RoutingTuning.verifies, !Task.isCancelled {
            let taken = TrackSupportOutcome(verified: verified, failure: failure)
            let inTurn = { () -> TrackSupportOutcome in
                var plain = before
                do { try self.verifyRoutingTrackSupportInTurn(order, verified: &plain) } catch { return TrackSupportOutcome(verified: plain, failure: error) }
                return TrackSupportOutcome(verified: plain, failure: nil)
            }
            let serial = inTurn()
            if serial != taken, !Task.isCancelled {
                // The library or a retained original may have changed between the two looks, or a read
                // failed: only a difference that stays while two checks in turn agree, with no read
                // failing, is a fault of checking side by side.
                var again = before
                var againFailure: Error? = nil
                do { try verifyRoutingTrackSupportSideBySide(order, verified: &again, width: width) } catch { againFailure = error }
                let sideBySide = TrackSupportOutcome(verified: again, failure: againFailure)
                let serialAgain = inTurn()
                if !Task.isCancelled, serial == serialAgain, !serial.readFailed, !sideBySide.readFailed {
                    precondition(sideBySide == serial, "track sources checked side by side differ from one at a time")
                }
            }
        }
        if let failure { throw failure }
    }

    /// What a source was found to agree with: its row and every stored point, by this build of the app. Parsing is a function of the
    /// bytes (checked against the row's SHA-256 on every read), the kind, title and id, so the same record means the same answer.
    private func trackSupportRecord(_ source: EvidenceSource, own: [TrackObservation]) -> String {
        "track-" + VerifiedPhotoEvidence.fingerprint(source: source, points: own)
    }
    private func trackSupportAgreed(_ record: String, of id: UUID) -> Bool {
        if RoutingTuning.verifies { return false }
        if verifiedTrackSupport[id] == record { return true }
        guard VerifiedPhotoEvidence.recorded(sourceID: id, in: verifiedEvidenceDirectory) == record else { return false }
        verifiedTrackSupport[id] = record
        return true
    }
    private func trackSupportFound(_ record: String, of id: UUID) {
        if verifiedTrackSupport.count >= 8 { verifiedTrackSupport.removeAll() }
        verifiedTrackSupport[id] = record
        VerifiedPhotoEvidence.record(record, sourceID: id, in: verifiedEvidenceDirectory)
    }

    private func verifyRoutingTrackSupportInTurn(_ order:[UUID], verified:inout Set<UUID>) throws {
        let sources = try database.entities("evidenceSource",as:EvidenceSource.self)
        for id in order {
            guard let source = sources.first(where: { $0.id == id }),
                  source.kind == .gpx || source.kind == .googleTimeline,
                  let raw = try rawEvidence(sourceID:id) else {
                throw LibraryError.temporal(String(localized: "경로를 뒷받침하는 위치 기록 원문이 없습니다. 보관함 백업과 연결 자료를 확인하세요."))
            }
            let stored = try database.trackPoints().filter { $0.sourceID == id }
            let record = trackSupportRecord(source, own: stored)
            if !trackSupportAgreed(record, of: id) {
                let parsed = try EvidenceImporter.parse(raw,kind:source.kind,title:source.title,sourceID:id)
                guard parsed.points.count == source.pointCount,
                      fingerprints(parsed.points) == fingerprints(stored) else {
                    throw Self.trackSupportMismatch
                }
                trackSupportFound(record, of: id)
            }
            verified.insert(id)
        }
    }
    private static var trackSupportMismatch: LibraryError {
        LibraryError.temporal(String(localized: "경로의 위치 기록과 보관한 원문이 일치하지 않습니다. 검증된 백업을 확인하세요."))
    }

    private enum TrackSupportCheck { case failed(Error), parsed(matches: Bool) }

    /// The originals are read on the connection and parsed side by side `width` at a time, so no more
    /// than `width` of them (each up to 64 MiB) are held at once; each window is taken in order before
    /// the next is read.
    private func verifyRoutingTrackSupportSideBySide(_ order:[UUID], verified:inout Set<UUID>, width: Int) throws {
        let sources = try database.entities("evidenceSource",as:EvidenceSource.self)
        let missing = LibraryError.temporal(String(localized: "경로를 뒷받침하는 위치 기록 원문이 없습니다. 보관함 백업과 연결 자료를 확인하세요."))
        // One at a time the track is read after the first source parsed; its error is thrown at that point below.
        var stored: Result<[TrackObservation], Error>? = nil
        var start = 0
        while start < order.count {
            let window = order[start..<min(start + max(1, width), order.count)]
            start = window.endIndex
            // The originals of this window, read on the connection in order up to the first that cannot
            // be read; the sources after it would not be reached one at a time either.
            var reads: [(source: EvidenceSource, raw: Data)] = [], readFailure: Error? = nil
            for id in window {
                do {
                    guard let source = sources.first(where: { $0.id == id }),
                          source.kind == .gpx || source.kind == .googleTimeline,
                          let raw = try rawEvidence(sourceID:id) else { throw missing }
                    reads.append((source, raw))
                } catch { readFailure = error; break }
            }
            if stored == nil, !reads.isEmpty { stored = Result { try database.trackPoints() } }
            let storedPoints = try? stored?.get()
            // A source already found to agree, with these very bytes and points, is not parsed again.
            var records: [String] = [], agreed: [Bool] = []
            for read in reads {
                let own = storedPoints?.filter { $0.sourceID == read.source.id } ?? []
                let record = trackSupportRecord(read.source, own: own)
                records.append(record); agreed.append(storedPoints != nil && trackSupportAgreed(record, of: read.source.id))
            }
            let known = agreed, readList = reads
            func check(_ read: (source: EvidenceSource, raw: Data)) -> TrackSupportCheck {
                if let at = readList.firstIndex(where: { $0.source.id == read.source.id }), known[at] { return .parsed(matches: true) }
                do {
                    let parsed = try EvidenceImporter.parse(read.raw, kind: read.source.kind, title: read.source.title, sourceID: read.source.id)
                    guard let storedPoints else { return .parsed(matches: false) }
                    let own = storedPoints.filter { $0.sourceID == read.source.id }
                    return .parsed(matches: parsed.points.count == read.source.pointCount && fingerprints(parsed.points) == fingerprints(own))
                } catch { return .failed(error) }
            }
            // Nothing here throws and the caller's cancellation was never looked at, so the map always finishes.
            let checks = (try? ParallelWork.orderedMap(reads, width: width, observesTask: false, check)) ?? reads.map(check)
            reads.removeAll()
            for (index, id) in window.enumerated() {
                guard index < checks.count else { throw readFailure ?? missing }
                switch checks[index] {
                case .failed(let error): throw error
                case .parsed(let matches):
                    if case .failure(let error)? = stored { throw error }
                    guard matches else { throw Self.trackSupportMismatch }
                    if !known[index] { trackSupportFound(records[index], of: id) }
                }
                verified.insert(id)
            }
        }
    }
}

/// What a check of track sources left: the sources it counted and the error it threw, if any.
private struct TrackSupportOutcome: Equatable {
    let verified: Set<UUID>
    let failure: String?
    /// The library or a retained original could not be read, rather than a source refused.
    let readFailed: Bool
    init(verified: Set<UUID>, failure: Error?) {
        self.verified = verified
        self.failure = failure.map { "\($0)" }
        if let error = failure as? LibraryError, case .temporal = error { readFailed = false } else { readFailed = failure != nil }
    }
    static func == (lhs: Self, rhs: Self) -> Bool { lhs.verified == rhs.verified && lhs.failure == rhs.failure }
}

private struct RoutingTrackFingerprint: Equatable {
    let segment:String, path:String
    let time:Date, coordinate:GeoCoordinate
    let accuracy:Double?
    let origin:TrackObservation.Origin
}
private func fingerprints(_ points:[TrackObservation]) -> [RoutingTrackFingerprint] {
    points.sorted { $0.sourcePath == $1.sourcePath ? $0.segmentID < $1.segmentID : $0.sourcePath < $1.sourcePath }
        .map { RoutingTrackFingerprint(segment:$0.segmentID,path:$0.sourcePath,time:$0.timestamp,coordinate:$0.coordinate,accuracy:$0.accuracyMeters,origin:$0.origin) }
}
