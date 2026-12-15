import Foundation

extension TrackObservation {
    /// Only the producer's exact photo relationship is evidence. Nearby
    /// photos and similar timestamps cannot substitute for that link.
    public var recallPhotoID: UUID? {
        let expected: String = switch origin {
        case .photoGPS: isStandingRough ? Self.standingRoughPathName : "embeddedGPS"
        case .humanPhotoPlace: "humanPlace"
        case .reviewedPhotoLocation: "reviewedLocation"
        case .automaticPhotoPlace: "automaticPlace"
        default: ""
        }
        guard !expected.isEmpty else { return nil }
        let fields = sourcePath.split(separator: "/", omittingEmptySubsequences: false)
        guard fields.count == 3, fields[0] == "photos", fields[2] == expected else { return nil }
        return UUID(uuidString: String(fields[1]))
    }
}
