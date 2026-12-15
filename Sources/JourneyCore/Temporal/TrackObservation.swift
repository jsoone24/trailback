import Foundation

public struct TrackObservation: Identifiable, Codable, Equatable, Sendable {
    public enum Origin: String, Codable, Sendable { case recordedTrack, reportedLocation, timelineDerived, photoGPS, humanPhotoPlace, reviewedPhotoLocation
        /// Where the app moved a photo whose recorded position it set aside, by a recorded rule and
        /// the readings around it: inferred, never a GPS reading, and never the owner's decision.
        case automaticPhotoPlace
        public var isPhotoEvidence: Bool { self == .photoGPS || self == .humanPhotoPlace || self == .reviewedPhotoLocation || self == .automaticPhotoPlace }
        public var isTrackEvidence: Bool { self == .recordedTrack || self == .reportedLocation }
    }
    public let id: UUID
    public let sourceID: UUID
    public let segmentID: String
    public let timestamp: Date
    public let coordinate: GeoCoordinate
    public let accuracyMeters: Double?
    public let origin: Origin
    public let sourcePath: String
    public init(sourceID: UUID, segmentID: String, timestamp: Date, coordinate: GeoCoordinate, accuracyMeters: Double?, origin: Origin, sourcePath: String, id: UUID = UUID()) {
        self.id = id
        self.sourceID = sourceID
        self.segmentID = segmentID
        self.timestamp = timestamp
        self.coordinate = coordinate
        self.accuracyMeters = accuracyMeters
        self.origin = origin
        self.sourcePath = sourcePath
    }
    /// The last path component of a rough photo reading the route passes through
    /// (`PhotoFixFusion.standingRough`): its stated error is over the usual limit, yet it stays in the chain.
    static let standingRoughPathName = "standingRoughGPS"
    var isStandingRough: Bool { origin == .photoGPS && sourcePath.hasSuffix("/" + Self.standingRoughPathName) }
}
