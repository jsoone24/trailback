import Foundation

/// Explanation of an existing routing attempt, never replacement geometry.
public struct RecallRoadAttachmentDiagnostic: Sendable, Identifiable {
    public enum Attachment: Sendable, Equatable {
        case eligible, excludedByProfile, noMappedRoad, outsideExtract
    }
    public enum Connectivity: Sendable, Equatable {
        case notEvaluated, disconnected, commonComponent
    }
    public enum PathCheck: String, Sendable {
        case notChecked, attachmentChoicesInsufficient, directedConnectionMissing, turnRestriction,
             sameLocation, timeConflict, fitsRecordedTime, searchLimit
    }
    /// Describes mapped geometry only. No match, direction, or right of access is implied.
    public enum NearbyRoad: Sendable, Equatable {
        case nearest(name: String?, highway: String?, distanceMeters: Double)
        case noneWithin(meters: Double)
    }
    /// Closest eligible segment within the search radius, not evidence it was traveled.
    public struct RoadPosition: Sendable, Equatable {
        public let coordinate: GeoCoordinate
        public let distanceMeters: Double
        public let name: String?
    }
    /// A projected point on mapped indoor geometry, independent of the route match.
    /// A boarding bridge can never identify which gate a traveler boarded at.
    public struct IndoorReference: Identifiable, Sendable, Equatable {
        public enum Kind: Sendable { case corridor, boardingBridge }
        public let id: Int64 // Source way, not a gate identifier.
        public let mapLabel: String?
        public let kind: Kind
        public let position: GeoCoordinate
        public let distanceMeters: Double
    }
    public struct Point: Sendable, Identifiable, Equatable {
        public let id: UUID
        public let timestamp: Date
        public let photoID: UUID?
        public let attachment: Attachment

        public let coordinate: GeoCoordinate
        public let roadPosition: RoadPosition?
        public internal(set) var indoorReferences: [IndoorReference] = []
        public internal(set) var indoorReferenceCount = 0
        public var indoorReference: IndoorReference? { indoorReferences.first }
        public let nearbyRoad: NearbyRoad?

        /// Use only the travel timeline. A camera's unresolved wall time cannot anchor a ticket comparison.
        public func surroundingPhotos(in photos: [TripPhotoMoment]) -> [TripPhotoMoment] {
            photos.filter { $0.time.map { abs($0.timeIntervalSince(timestamp)) <= 15 * 60 } ?? false }
                .sorted { ($0.time!, $0.id.uuidString) < ($1.time!, $1.id.uuidString) }
        }

        init(observation: TrackObservation, attachment: Attachment, nearbyRoad: NearbyRoad? = nil, roadPosition: RoadPosition? = nil) {
            coordinate = observation.coordinate; self.roadPosition = roadPosition
            self.nearbyRoad = nearbyRoad
            id = observation.id; timestamp = observation.timestamp; self.attachment = attachment
            photoID = observation.recallPhotoID
        }
    }

    public let id: UUID
    public let movementID: UUID
    public let mode: RoadMode
    public let sourceTitle: String
    public let radiusMeters: Double
    public let points: [Point]
    public let connectivity: Connectivity
    public let unavailable: Bool
    public internal(set) var pathCheck: PathCheck = .notChecked
}
