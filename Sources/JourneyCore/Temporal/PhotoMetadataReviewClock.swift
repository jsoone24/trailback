import Foundation

extension LibrarySession {
    /// Saves each photo's own clock setting (nil goes back to the camera's time) in one transaction:
    /// every setting is saved or none is. Unlike `correctClock`, two photos may get the same set
    /// capture time here (a RAW and its JPEG, two frames between the same neighbours), because each
    /// setting was worked out for that photo alone rather than copied across a selection.
    @discardableResult
    public func correctClocks(_ settings: [UUID: ClockParameters?], reason: String) throws -> [ClockRevision] {
        guard !settings.isEmpty else { return [] }
        guard !reason.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            throw LibraryError.temporal(String(localized: "촬영 시각을 바꾸려는 근거를 적으세요."))
        }
        var latest: [UUID: UUID] = [:]
        for revision in try database.entities("clockRevision", as: ClockRevision.self) where settings[revision.photoID] != nil {
            latest[revision.photoID] = revision.id
        }
        let now = Date()
        var revisions: [ClockRevision] = []
        for (id, parameters) in settings.sorted(by: { $0.key.uuidString < $1.key.uuidString }) {
            guard let photo = try database.photo(id: id) else { throw LibraryError.temporal(String(localized: "보관함에서 사진을 찾을 수 없습니다.")) }
            let resolution = try CameraClock.resolve(photo.metadata, parameters: parameters)
            guard parameters == nil || resolution.corrected != nil else {
                throw LibraryError.temporal(String(localized: "\(String(describing: photo.filename))에는 보정할 수 있는 촬영 시각이 없습니다. 이 사진은 촬영 시각을 직접 지정하세요."))
            }
            revisions.append(ClockRevision(id: UUID(), photoID: id, parameters: parameters, createdAt: now, reason: reason,
                supersedesID: latest[id]))
        }
        try database.execute("BEGIN IMMEDIATE")
        do {
            for revision in revisions { try database.insert(revision, id: revision.id, kind: "clockRevision") }
            try database.execute("COMMIT")
        } catch { try? database.execute("ROLLBACK"); throw error }
        return revisions
    }
}
