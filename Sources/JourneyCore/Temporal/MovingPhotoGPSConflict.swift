import Foundation

extension LibrarySession {
    /// Review evidence only. EXIF model names distinguish different camera models,
    /// not device identities, and clocks may be wrong even when offsets are present.
    static func movingPhotoGPSConflict(_ target: PhotoSimilarityFacts, between a: PhotoSimilarityFacts,
                                       and b: PhotoSimilarityFacts) -> Bool {
        guard [target, a, b].allSatisfy({ $0.locationBasis == .embedded && $0.locationRevisionID == nil }),
              let camera = target.camera, !camera.isEmpty, let other = a.camera, !other.isEmpty,
              other == b.camera, other != camera,
              let start = a.time, let middle = target.time, let end = b.time,
              let x = a.coordinate, let suspect = target.coordinate, let y = b.coordinate else { return false }
        let before = middle.timeIntervalSince(start), after = end.timeIntervalSince(middle)
        guard before > 0, after > 0, before + after <= 90 else { return false }
        let span = GeoMath.distance(x, y)
        // The stationary-neighbor rule already handles distances up to 150 m.
        // Require a plausible local transit between the references and an
        // implausibly fast detour on BOTH sides; never interpolate a position.
        guard span > 150, span <= 1000, span / (before + after) <= 25 else { return false }
        let outbound = GeoMath.distance(x, suspect), inbound = GeoMath.distance(suspect, y)
        return min(outbound, inbound) > 1000 && outbound / before > 65 && inbound / after > 65
    }
}
