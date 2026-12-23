import Foundation

extension LibrarySession {
    public func knowledgeSnapshot() throws -> KnowledgeSnapshot {
        try database.execute("BEGIN DEFERRED")
        do { let result = try readKnowledge(); try database.execute("COMMIT"); return result }
        catch { try? database.execute("ROLLBACK"); throw error }
    }
    func readKnowledge() throws -> KnowledgeSnapshot {
        try KnowledgeSnapshot(captures: database.entities("knowledgeCapture", as: KnowledgeCapture.self), revisions: database.entities("knowledgeRevision", as: KnowledgeRevision.self))
    }
    /// No network access: preserve only text and a user-supplied source URL.
    @discardableResult public func captureKnowledge(title: String, text: String, sourceURL: String? = nil) throws -> KnowledgeCapture {
        let url = try sourceURL.map { try KnowledgeURL.validate($0) }
        guard !title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty, title.utf8.count <= 1600,
              text.utf8.count <= 1_048_576, url != nil || !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            throw KnowledgeError.invalid(String(localized: "제목과 본문 또는 출처 링크를 입력하세요."))
        }
        return try knowledgeTransaction {
            let capture = KnowledgeCapture(id: UUID(), originalTitle: title, originalText: text, sourceURL: url, capturedAt: Date())
            try database.insert(capture, id: capture.id, kind: "knowledgeCapture")
            _ = try persistKnowledge(itemID: capture.id, previous: nil, title: title, notes: "", classification: .researched,
                tripID: nil, day: nil, place: "", coordinate: nil, archived: false, reason: "사용자가 직접 수집")
            return capture
        }
    }
    @discardableResult public func reviseKnowledge(itemID: UUID, expectedRevisionID: UUID, title: String, notes: String,
        classification: KnowledgeClassification, tripID: UUID? = nil, day: String? = nil, place: String = "", coordinate: GeoCoordinate? = nil,
        archived: Bool = false, reason: String) throws -> KnowledgeRevision {
        try knowledgeTransaction {
            let state = try readKnowledge()
            guard state.captures.contains(where: { $0.id == itemID }), let previous = state.revisions.last(where: { $0.itemID == itemID }) else { throw KnowledgeError.invalid(String(localized: "자료를 찾을 수 없습니다.")) }
            guard previous.id == expectedRevisionID else { throw KnowledgeError.changed }
            return try persistKnowledge(itemID: itemID, previous: previous.id, title: title, notes: notes, classification: classification,
                tripID: tripID, day: day, place: place, coordinate: coordinate, archived: archived, reason: reason)
        }
    }
    @discardableResult public func restoreKnowledge(revisionID: UUID, expectedRevisionID: UUID, reason: String) throws -> KnowledgeRevision {
        try knowledgeTransaction {
            let state = try readKnowledge()
            guard let target = state.revisions.first(where: { $0.id == revisionID }), let current = state.revisions.last(where: { $0.itemID == target.itemID }) else { throw KnowledgeError.invalid(String(localized: "복원할 기록을 찾을 수 없습니다.")) }
            guard current.id == expectedRevisionID else { throw KnowledgeError.changed }
            return try persistKnowledge(itemID: target.itemID, previous: current.id, title: target.title, notes: target.notes, classification: target.classification,
                tripID: target.tripID, day: target.day, place: target.place, coordinate: target.coordinate, archived: target.archived, reason: reason)
        }
    }
    func persistKnowledge(itemID: UUID, previous: UUID?, title: String, notes: String, classification: KnowledgeClassification,
        tripID: UUID?, day: String?, place: String, coordinate: GeoCoordinate?, archived: Bool, reason: String) throws -> KnowledgeRevision {
        let title = title.trimmingCharacters(in: .whitespacesAndNewlines), reason = reason.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !title.isEmpty, title.utf8.count <= 1600, notes.utf8.count <= 262144, place.utf8.count <= 2000,
              !reason.isEmpty, reason.utf8.count <= 8000 else { throw KnowledgeError.invalid(String(localized: "제목·정리 내용·장소·변경 이유의 길이를 확인하세요.")) }
        if let coordinate { _ = try GeoCoordinate(latitude: coordinate.latitude, longitude: coordinate.longitude) }
        if let tripID {
            guard let trip = try currentTrip(id: tripID)?.trip else { throw KnowledgeError.invalid(String(localized: "이 보관함의 여행을 선택하세요.")) }
            if let day {
                let formatter = ZoneFormatter(); formatter.locale = Locale(identifier: "en_US_POSIX"); formatter.calendar = Calendar(identifier: .gregorian)
                formatter.timeZone = TimeZone(identifier: trip.timeZoneID); formatter.dateFormat = "yyyy-MM-dd"; formatter.isLenient = false
                guard day.utf8.count == 10, let date = formatter.date(from: day), formatter.string(from: date) == day else { throw KnowledgeError.invalid(String(localized: "날짜는 유효한 YYYY-MM-DD 형식이어야 합니다.")) }
                var calendar = Calendar(identifier: .gregorian); calendar.timeZone = formatter.timeZone
                guard let interval = calendar.dateInterval(of: .day, for: date), interval.start <= trip.end, interval.end > trip.start else { throw KnowledgeError.invalid(String(localized: "선택한 여행 기간에 포함되는 날짜를 입력하세요.")) }
            }
        } else if day != nil { throw KnowledgeError.invalid(String(localized: "날짜를 연결하려면 먼저 여행을 선택하세요.")) }
        let revision = KnowledgeRevision(id: UUID(), itemID: itemID, title: title, notes: notes, classification: classification, tripID: tripID,
            day: day, place: place.trimmingCharacters(in: .whitespacesAndNewlines), coordinate: coordinate, archived: archived, reason: reason, createdAt: Date(), supersedesID: previous)
        try database.insert(revision, id: revision.id, kind: "knowledgeRevision"); return revision
    }
    func knowledgeTransaction<T>(_ body: () throws -> T) throws -> T {
        try database.execute("BEGIN IMMEDIATE")
        do { let result = try body(); try database.execute("COMMIT"); return result }
        catch { try? database.execute("ROLLBACK"); throw error }
    }
}

enum KnowledgeURL {
    static func validate(_ value: String) throws -> String {
        guard value.utf8.count <= 8192, !value.unicodeScalars.contains(where: { CharacterSet.whitespacesAndNewlines.contains($0) || CharacterSet.controlCharacters.contains($0) }),
              let components = URLComponents(string: value), ["http", "https"].contains(components.scheme?.lowercased() ?? ""),
              let host = components.host, !host.isEmpty, components.user == nil, components.password == nil,
              components.port.map({ (1...65535).contains($0) }) ?? true, components.url != nil else { throw KnowledgeError.invalid(String(localized: "계정 정보가 없는 올바른 http 또는 https 출처 링크를 입력하세요.")) }
        return value
    }
}
