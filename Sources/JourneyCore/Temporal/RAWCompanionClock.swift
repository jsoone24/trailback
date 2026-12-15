import Foundation

/// Catalog evidence for an inferred fixed offset, never a geographic zone or an EXIF edit.
public struct RAWClockEvidence: Codable, Equatable, Sendable {
    public let tripID, referenceID: UUID
    public let rawDigest, referenceDigest, referencePath, offset, wallTime: String
}

public struct RAWCompanionClock: Identifiable, Equatable, Sendable {
    public var id: UUID { raw.id }
    public let raw, reference: PhotoRecord
    public let offset: String
    public let instant: Date
    let parameters: ClockParameters
    let rawRevision, referenceRevision: UUID?

    public static func candidates(photos: [PhotoRecord], trip: TravelTrip, revisions: [ClockRevision],
                                  changed: Set<UUID>) throws -> [Self] {
        struct Key: Hashable { let source: UUID; let folder, stem: String }
        let members = Set(trip.photoIDs)
        let history = revisions.reduce(into: [UUID: ClockRevision]()) { $0[$1.photoID] = $1 }
        let rawTypes = PhotoDecoder.rawExtensions
        let renders = ["hif", "heif", "heic", "jpg", "jpeg"]
        var grouped: [Key: [PhotoRecord]] = [:]
        for p in photos {
            let path = p.relativePath as NSString
            guard !path.isAbsolutePath, !path.pathComponents.contains("..") else { continue }
            // Folder names may be case-sensitive. Count even unsupported renderings
            // (e.g. a third TIFF) so a supposedly unique candidate cannot hide a sibling.
            let key = Key(source: p.sourceID, folder: path.deletingLastPathComponent,
                          stem: (path.lastPathComponent as NSString).deletingPathExtension.lowercased())
            grouped[key, default: []].append(p)
        }
        func gpsOK(_ m: PhotoMetadata) -> Bool {
            guard m.hasValidHorizontalError else { return false }
            if m.latitude == nil && m.longitude == nil { return true }
            guard let a = m.latitude, let b = m.longitude else { return false }
            return (try? GeoCoordinate(latitude: a, longitude: b)) != nil
        }
        func digestOK(_ p: PhotoRecord) -> Bool {
            p.contentDigest?.range(of: #"^[0-9a-f]{64}$"#, options: .regularExpression) != nil
        }
        var result = [Self]()
        for group in grouped.values where group.count == 2 {
            try Task.checkCancellation()
            guard let raw = group.first(where: { rawTypes.contains(($0.relativePath as NSString).pathExtension.lowercased()) }),
                  let ref = group.first(where: { renders.contains(($0.relativePath as NSString).pathExtension.lowercased()) }),
                  members.contains(raw.id), members.contains(ref.id), !changed.contains(raw.id), !changed.contains(ref.id),
                  digestOK(raw), digestOK(ref), raw.contentDigest != ref.contentDigest,
                  history[raw.id]?.parameters == nil, history[ref.id]?.parameters == nil else { continue }
            let a = raw.metadata, b = ref.metadata
            guard a.timezoneOffset == nil, let offset = b.timezoneOffset, offset != "-00:00",
                  let zone = CameraClock.offsetZone(offset), let camera = a.camera, !camera.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
                  camera == b.camera, let wall = a.capturedAt, wall.utf8.count == 19, wall == b.capturedAt, a.dayKey != nil,
                  gpsOK(a), gpsOK(b) else { continue }
            if let x = a.latitude, let y = a.longitude, let u = b.latitude, let v = b.longitude,
               try GeoMath.distance(GeoCoordinate(latitude: x, longitude: y), GeoCoordinate(latitude: u, longitude: v)) > 100 { continue }
            let parameters = ClockParameters(timeZoneID: zone.identifier)
            guard let instant = try? CameraClock.resolve(b).original, (trip.start...trip.end).contains(instant),
                  (try? CameraClock.resolve(a, parameters: parameters).corrected) == instant else { continue }
            result.append(Self(raw: raw, reference: ref, offset: offset, instant: instant, parameters: parameters,
                               rawRevision: history[raw.id]?.id, referenceRevision: history[ref.id]?.id))
        }
        return result.sorted { ($0.instant, $0.raw.relativePath, $0.id.uuidString) < ($1.instant, $1.raw.relativePath, $1.id.uuidString) }
    }
}
