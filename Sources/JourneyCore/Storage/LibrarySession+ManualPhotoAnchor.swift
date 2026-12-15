import Foundation

extension LibrarySession {
    /// Works offline and with name-only evidence. It does not add GPS observations or touch originals.
    @discardableResult public func setPhotoPlaceAnchor(photoID: UUID, expectedRevisionID: UUID?, placeName: String,
        coordinate: GeoCoordinate?, radiusMeters: Double?, reason: String, aiReviewID: UUID? = nil, mapPlace: PhotoMapPlaceReference? = nil) throws -> PhotoLocationRevision {
        try saveAnchors([(photoID, expectedRevisionID)], placeName: placeName, coordinate: coordinate, radiusMeters: radiusMeters,
            reason: reason, aiReviewID: aiReviewID, mapPlace: mapPlace)[0]
    }

    /// One place for several photos, saved together or not at all: a photo whose location record
    /// changed since the screen opened saves none of them. A reviewed AI explanation is one photo's, so
    /// a batch carries none.
    @discardableResult public func setPhotoPlaceAnchors(_ photos: [(photoID: UUID, expectedRevisionID: UUID?)], placeName: String,
        coordinate: GeoCoordinate?, radiusMeters: Double?, reason: String, mapPlace: PhotoMapPlaceReference? = nil) throws -> [PhotoLocationRevision] {
        try saveAnchors(photos, placeName: placeName, coordinate: coordinate, radiusMeters: radiusMeters, reason: reason, aiReviewID: nil, mapPlace: mapPlace)
    }

    private func saveAnchors(_ photos: [(photoID: UUID, expectedRevisionID: UUID?)], placeName: String, coordinate: GeoCoordinate?,
        radiusMeters: Double?, reason: String, aiReviewID: UUID?, mapPlace: PhotoMapPlaceReference?) throws -> [PhotoLocationRevision] {
        guard !photos.isEmpty, Set(photos.map(\.photoID)).count == photos.count, aiReviewID == nil || photos.count == 1 else {
            throw AIPhotoError.invalidContext
        }
        try database.execute("BEGIN IMMEDIATE")
        do {
            let state = try temporalSnapshot()
            var saved: [PhotoLocationRevision] = []
            for (photoID, expectedRevisionID) in photos {
                guard let photo = try database.photo(id: photoID) else { throw LibraryError.temporal(String(localized: "사진을 찾을 수 없습니다.")) }
                let current = state.locationRevision(for: photoID)
                guard current?.id == expectedRevisionID else { throw LibraryError.temporal(String(localized: "사진의 위치 기록이 바뀌었습니다. 최신 내용을 열고 다시 연결하세요.")) }
                let reference = try aiReviewID.map { reviewID in
                    let historical = state.locationRevisions.last(where:{ $0.photoID == photoID && $0.manualAnchor?.aiExplanation?.reviewID == reviewID })?.manualAnchor?.aiExplanation
                    let value = try aiPhotoPlaceReference(photoID:photoID,reviewID:reviewID,requireCurrent:historical == nil)
                    guard historical == nil || historical == value else { throw AIPhotoError.invalidContext }
                    return value
                }
                let anchor = try ManualPhotoAnchor(placeName: placeName, coordinate: coordinate, radiusMeters: radiusMeters, reason: reason,
                    originalSHA256: photo.contentDigest ?? reference?.originalSHA256, aiExplanation:reference,mapPlace:mapPlace)
                let revision = PhotoLocationRevision(id: UUID(), photoID: photoID, estimate: nil, correctedTime: nil,
                    clockRevisionID: state.clockRevision(for: photoID)?.id, createdAt: Date(), reason: anchor.reason,
                    supersedesID: expectedRevisionID, manualAnchor: anchor,
                    placeAssociationOnly: (mapPlace?.isArea == true || (coordinate == nil && current?.manualAnchor?.coordinate == nil)) ? true : nil)
                try database.insert(revision, id: revision.id, kind: "locationRevision")
                saved.append(revision)
            }
            try verifyPhotoMapPlaceReferences(mapPlace.map { [$0] } ?? [])
            try database.execute("COMMIT"); return saved
        } catch { try? database.execute("ROLLBACK"); throw error }
    }

    @discardableResult public func clearPhotoPlaceAnchor(photoID: UUID, expectedRevisionID: UUID) throws -> PhotoLocationRevision {
        try database.execute("BEGIN IMMEDIATE")
        do {
            let state = try temporalSnapshot()
            guard let current = state.locationRevision(for: photoID), current.id == expectedRevisionID, current.manualAnchor != nil else {
                throw LibraryError.temporal(String(localized: "직접 연결한 장소가 바뀌었거나 없습니다. 최신 내용을 확인하세요."))
            }
            let associationOnly = current.isNameOnlyAssociation
            let prior = associationOnly ? state.routingLocationRevision(for: photoID) : nil
            let revision = PhotoLocationRevision(id: UUID(), photoID: photoID, estimate: prior?.estimate, correctedTime: prior?.correctedTime,
                clockRevisionID: associationOnly ? prior?.clockRevisionID : state.clockRevision(for: photoID)?.id,
                createdAt: Date(), reason: associationOnly ? "장소 이름 연결 해제 · 기존 위치 기록 유지" : "직접 연결한 장소 해제 · 원본 위치 기준으로 복원",
                supersedesID: current.id, manualAnchor: prior?.manualAnchor, placeAssociationOnly: associationOnly ? true : nil)
            try database.insert(revision, id: revision.id, kind: "locationRevision")
            try database.execute("COMMIT"); return revision
        } catch { try? database.execute("ROLLBACK"); throw error }
    }
}

/// A photo's place as its latest location record leaves it, so an in-place edit can be undone:
/// the owner's anchor, a reviewed estimate with the time it was made for, or neither (`recorded`:
/// the photo's own GPS, or where the app places it).
public struct PhotoPlaceSetting: Equatable, Sendable {
    public let anchor: ManualPhotoAnchor?
    let estimate: LocationEstimate?
    let correctedTime: Date?
    let clockRevisionID: UUID?
    let associationOnly: Bool?
    /// When this only names a place (an area, or a name without a pin): the record the route goes by
    /// beneath it (`TemporalSnapshot.routingLocationRevision`), written first when this is put back, so
    /// the route comes back with the name. At most one; empty otherwise.
    let routing: [PhotoPlaceSetting]

    /// No place of the owner's.
    public static let recorded = PhotoPlaceSetting(anchor: nil)
    /// The owner's place (or an estimate the owner accepted, `ManualPhotoAnchor.estimated`); nil is `recorded`.
    public init(anchor: ManualPhotoAnchor?) {
        self.anchor = anchor; estimate = nil; correctedTime = nil; clockRevisionID = nil; routing = []
        associationOnly = anchor.map { $0.coordinate == nil || $0.mapPlace?.isArea == true } == true ? true : nil
    }
    init(revision: PhotoLocationRevision?, routing: PhotoLocationRevision?? = nil) {
        anchor = revision?.manualAnchor; estimate = revision?.estimate; correctedTime = revision?.correctedTime
        clockRevisionID = revision?.clockRevisionID; associationOnly = revision?.placeAssociationOnly
        self.routing = routing.map { [PhotoPlaceSetting(revision: $0)] } ?? []
    }
}

extension TemporalSnapshot {
    /// What `LibrarySession.setPhotoPlaces` would need to put the photo's place back as it is now: also
    /// the record the route goes by, when the latest one only names a place.
    public func placeSetting(for photoID: UUID) -> PhotoPlaceSetting {
        let latest = locationRevision(for: photoID)
        return PhotoPlaceSetting(revision: latest, routing: latest?.placeAssociationOnly == true ? .some(routingLocationRevision(for: photoID)) : nil)
    }
}

extension LibrarySession {
    /// Sets each photo's place in one transaction, every one or none, and returns the settings they
    /// had, so the change can be undone by setting those back. Each record supersedes the photo's
    /// latest one as it is when this runs, so an undo after other edits still applies. Originals and
    /// GPS readings are untouched.
    @discardableResult
    public func setPhotoPlaces(_ places: [UUID: PhotoPlaceSetting], reason: String) throws -> [UUID: PhotoPlaceSetting] {
        guard !places.isEmpty else { return [:] }
        let note = reason.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !note.isEmpty else { throw LibraryError.temporal(String(localized: "사진 위치를 바꾸는 근거가 필요합니다.")) }
        try database.execute("BEGIN IMMEDIATE")
        do {
            let state = try temporalSnapshot()
            var previous: [UUID: PhotoPlaceSetting] = [:]
            let now = Date()
            for (photoID, place) in places.sorted(by: { $0.key.uuidString < $1.key.uuidString }) {
                guard try database.photo(id: photoID) != nil else { throw LibraryError.temporal(String(localized: "사진을 찾을 수 없습니다.")) }
                var supersedes = state.locationRevision(for: photoID)?.id
                previous[photoID] = state.placeSetting(for: photoID)
                // The record the route goes by first, then the name over it.
                for layer in place.routing + [place] {
                    let revision = PhotoLocationRevision(id: UUID(), photoID: photoID, estimate: layer.estimate, correctedTime: layer.correctedTime,
                        clockRevisionID: layer.estimate != nil ? layer.clockRevisionID : state.clockRevision(for: photoID)?.id,
                        createdAt: now, reason: layer.anchor?.reason ?? note, supersedesID: supersedes, manualAnchor: layer.anchor,
                        placeAssociationOnly: layer.associationOnly)
                    try database.insert(revision, id: revision.id, kind: "locationRevision")
                    supersedes = revision.id
                }
            }
            try verifyPhotoMapPlaceReferences(places.values.flatMap { ($0.routing + [$0]).compactMap { $0.anchor?.mapPlace } }, bytesMayBeMissing: true)
            try database.execute("COMMIT")
            return previous
        } catch { try? database.execute("ROLLBACK"); throw error }
    }
}

extension LibrarySession {
    /// Puts back, for each photo, the reviewed estimate made for the time it has again (after ⌘Z of a
    /// time edit): an estimate holds only for the clock record it was made with, and the time that
    /// came back is a new record. Only an estimate whose time is the photo's time now is put back;
    /// a name over it stays over it. Returns the photos whose estimate holds again.
    @discardableResult
    public func reviveReviewedEstimates(_ photoIDs: Set<UUID>, reason: String) throws -> Set<UUID> {
        guard !photoIDs.isEmpty else { return [] }
        try database.execute("BEGIN IMMEDIATE")
        do {
            let state = try temporalSnapshot()
            var revived: Set<UUID> = []
            let now = Date()
            for photoID in photoIDs.sorted(by: { $0.uuidString < $1.uuidString }) {
                guard let photo = try database.photo(id: photoID), let latest = state.locationRevision(for: photoID) else { continue }
                let named = latest.placeAssociationOnly == true
                guard let routing = named ? state.routingLocationRevision(for: photoID) : latest, routing.manualAnchor == nil,
                      let estimate = routing.estimate, let time = routing.correctedTime else { continue }
                let clock = state.clockRevision(for: photoID)
                guard routing.clockRevisionID != clock?.id,
                      try CameraClock.resolve(photo.metadata, parameters: clock?.parameters).corrected == time else { continue }
                let copy = PhotoLocationRevision(id: UUID(), photoID: photoID, estimate: estimate, correctedTime: time, clockRevisionID: clock?.id,
                    createdAt: now, reason: reason, supersedesID: latest.id)
                try database.insert(copy, id: copy.id, kind: "locationRevision")
                if named {
                    let name = PhotoLocationRevision(id: UUID(), photoID: photoID, estimate: latest.estimate, correctedTime: latest.correctedTime,
                        clockRevisionID: latest.clockRevisionID, createdAt: now, reason: latest.reason, supersedesID: copy.id,
                        manualAnchor: latest.manualAnchor, placeAssociationOnly: true)
                    try database.insert(name, id: name.id, kind: "locationRevision")
                }
                revived.insert(photoID)
            }
            try database.execute("COMMIT")
            return revived
        } catch { try? database.execute("ROLLBACK"); throw error }
    }
}
