import Foundation

extension LibrarySession {
    static func embeddedConflictPhotoID(_ point: TrackObservation) -> UUID? {
        guard point.origin == .photoGPS else { return nil }
        let fields = point.sourcePath.split(separator: "/")
        guard fields.count == 3, fields[0] == "photos", (fields[2] == "embeddedGPS" || point.isStandingRough) else { return nil }
        return UUID(uuidString: String(fields[1]))
    }

    /// Include the interior of the same recorded fix, not only the two photos
    /// next to an implausible jump. A different located photo ends the run.
    static func photosSharingConflictedFix(in timed: [PhotoSimilarityFacts], conflicts: Set<UUID>) -> Set<UUID> {
        guard !conflicts.isEmpty else { return [] }
        var members = conflicts
        for (i, seed) in timed.enumerated() where conflicts.contains(seed.photoID) {
            guard seed.locationBasis == .embedded, seed.timeBasis == .embedded, let coordinate = seed.coordinate,
                  let model = seed.camera, !model.isEmpty, let t = seed.time else { continue }
            for step in [-1, 1] {
                var j = i + step
                while timed.indices.contains(j), abs(j - i) <= 256 {
                    let adjacent = timed[j]
                    guard let stamp = adjacent.time, abs(stamp.timeIntervalSince(t)) <= 900 else { break }
                    if adjacent.coordinate != nil {
                        guard adjacent.locationBasis == .embedded, adjacent.timeBasis == .embedded,
                              adjacent.camera == model, adjacent.coordinate == coordinate else { break }
                        members.insert(adjacent.photoID)
                    }
                    j += step
                }
            }
        }
        return members
    }

    /// For a photo already in an intercity conflict, skip only identical readings
    /// from that camera. A contradictory located reference stops the search.
    static func repeatedGPSReferences(in timed: [PhotoSimilarityFacts], at index: Int) -> [PhotoSimilarityFacts]? {
        let target = timed[index]
        guard target.locationBasis == .embedded, let time = target.time,
              let coordinate = target.coordinate, let camera = target.camera, !camera.isEmpty else { return nil }
        func nearby(_ indices: some Sequence<Int>) -> [PhotoSimilarityFacts] {
            var facts: [PhotoSimilarityFacts] = []
            for i in indices.prefix(256) {
                let fact = timed[i]
                guard let date = fact.time, abs(date.timeIntervalSince(time)) <= 900 else { break }
                if fact.coordinate != nil { facts.append(fact) }
            }
            return facts
        }
        func repeats(_ fact: PhotoSimilarityFacts) -> Bool {
            fact.locationBasis == .embedded && fact.camera == camera && fact.coordinate == coordinate
        }
        let before = nearby(timed.indices[..<index].reversed())
        let after = nearby(timed.indices[(index + 1)...])
        guard before.filter(repeats).count + after.filter(repeats).count >= 2,
              let first = before.first(where: { !repeats($0) }),
              let last = after.first(where: { !repeats($0) }),
              let firstTime = first.time, let lastTime = last.time, firstTime < time, time < lastTime,
              lastTime.timeIntervalSince(firstTime) <= 900, first.locationBasis == .embedded, last.locationBasis == .embedded,
              let firstCamera = first.camera, !firstCamera.isEmpty, firstCamera != camera,
              let lastCamera = last.camera, !lastCamera.isEmpty, lastCamera != camera,
              let a = first.coordinate, let b = last.coordinate, GeoMath.distance(a, b) <= 150,
              GeoMath.distance(coordinate, a) > 500, GeoMath.distance(coordinate, b) > 500 else { return nil }
        return [first, last]
    }
}
