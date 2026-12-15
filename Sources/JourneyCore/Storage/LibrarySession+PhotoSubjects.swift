import Foundation

extension LibrarySession {
    public func photoSubjects(for photoID: UUID) throws -> [PhotoSubject] {
        guard let photo = try database.photo(id: photoID) else { return [] }
        return try PhotoSubject.active(database.entities("photoSubject", as: PhotoSubject.self), photos: [photo])[photoID] ?? []
    }

    /// Record only an explicitly confirmed subject. No time/location revision or
    /// trip analysis is created. Reads work on retained records with the drive offline.
    @discardableResult public func recordPhotoSubject(photo: PhotoRecord, name: String,
        mapPlace: PhotoMapPlaceReference? = nil, aiReviewID: UUID? = nil) throws -> PhotoSubject {
        let name = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !name.isEmpty, name.utf8.count <= 800, !name.unicodeScalars.contains(where: CharacterSet.controlCharacters.contains),
              mapPlace == nil || name == mapPlace?.name else { throw LibraryError.temporal(String(localized: "사진에 보이는 장소 이름을 확인하세요.")) }
        try database.execute("BEGIN IMMEDIATE")
        do {
            guard try database.photo(id: photo.id) == photo else { throw AIPhotoError.staleInput }
            let active = try PhotoSubject.active(database.entities("photoSubject", as: PhotoSubject.self), photos: [photo])[photo.id] ?? []
            guard !active.contains(where: { $0.name.localizedCaseInsensitiveCompare(name) == .orderedSame && $0.mapPlace?.id == mapPlace?.id }) else {
                throw LibraryError.temporal(String(localized: "이 사진에 이미 기록한 피사체입니다."))
            }
            if let mapPlace { try verifyPhotoMapPlaceReferences([mapPlace]) }
            let ai = try aiReviewID.map { try aiPhotoPlaceReference(photoID: photo.id, reviewID: $0, requireCurrent: true) }
            if let ai {
                let state = try readAIPhotoSnapshot()
                guard let mapPlace, let result = state.results.first(where: { $0.id == ai.resultID }),
                      let job = state.jobs.first(where: { $0.id == ai.jobID }),
                      result.correlation?.mapPlaceMatches?.contains(where: { job.context.mapPlace(for: $0.candidateID) == mapPlace }) == true
                else { throw AIPhotoError.invalidContext }
            }
            let record = PhotoSubject(id: UUID(), photoID: photo.id, originalSHA256: photo.contentDigest,
                fingerprint: photo.fingerprint, name: name, mapPlace: mapPlace, aiReview: ai, recordedAt: Date(), removesID: nil)
            try database.insert(record, id: record.id, kind: "photoSubject")
            try Task.checkCancellation(); try database.execute("COMMIT"); return record
        } catch { try? database.execute("ROLLBACK"); throw error }
    }

    public func removePhotoSubject(_ subject: PhotoSubject) throws {
        try database.execute("BEGIN IMMEDIATE")
        do {
            guard let photo = try database.photo(id: subject.photoID) else { throw AIPhotoError.staleInput }
            let active = try PhotoSubject.active(database.entities("photoSubject", as: PhotoSubject.self), photos: [photo])
            guard active[subject.photoID]?.contains(subject) == true else { throw AIPhotoError.staleInput }
            let marker = PhotoSubject(id: UUID(), photoID: subject.photoID, originalSHA256: subject.originalSHA256,
                fingerprint: subject.fingerprint, name: subject.name, mapPlace: subject.mapPlace, aiReview: subject.aiReview,
                recordedAt: Date(), removesID: subject.id)
            try database.insert(marker, id: marker.id, kind: "photoSubject")
            try Task.checkCancellation(); try database.execute("COMMIT")
        } catch { try? database.execute("ROLLBACK"); throw error }
    }
}
