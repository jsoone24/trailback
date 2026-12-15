import Foundation

/// Display-only position and provenance. Resolving a marker never writes evidence or establishes a route.
public struct PhotoMapPosition: Equatable, Sendable {
    public enum Basis: Sendable { case proposal, humanAnchor, reviewedEstimate, embedded, unknown }
    public let coordinate: GeoCoordinate?
    public let basis: Basis
    public let hasStaleReview: Bool
    public let hasStaleProposal: Bool
}

extension TemporalSnapshot {
    public func mapPosition(for photo: PhotoRecord, proposal: GeotagProposal? = nil) -> PhotoMapPosition {
        let latest = locationRevision(for: photo.id)
        let revision = latest?.placeAssociationOnly == true ? routingLocationRevision(for: photo.id) : latest
        let staleReview = revision?.manualAnchor == nil && revision?.estimate != nil &&
            revision?.clockRevisionID != clockRevision(for: photo.id)?.id
        var staleProposal = false
        if let proposal, proposal.photoID == photo.id {
            let corrected = try? CameraClock.resolve(photo.metadata, parameters: clockParameters(for: photo.id)).corrected
            if proposal.clockRevisionID == clockRevision(for: photo.id)?.id, corrected == proposal.correctedTime {
                return PhotoMapPosition(coordinate: proposal.estimate.coordinate, basis: .proposal,
                    hasStaleReview: staleReview, hasStaleProposal: false)
            }
            staleProposal = true
        }
        // A named association without coordinates deliberately stays unplaced, even when EXIF has GPS.
        // An estimate the owner accepted (`ManualPhotoAnchor.estimated`) stays an estimate.
        if let anchor = revision?.manualAnchor {
            return PhotoMapPosition(coordinate: anchor.coordinate, basis: anchor.isEstimate ? .reviewedEstimate : .humanAnchor,
                hasStaleReview: staleReview, hasStaleProposal: staleProposal)
        }
        if !staleReview, let estimate = revision?.estimate {
            return PhotoMapPosition(coordinate: estimate.coordinate, basis: .reviewedEstimate,
                hasStaleReview: false, hasStaleProposal: staleProposal)
        }
        let embedded: GeoCoordinate?
        if let latitude = photo.metadata.latitude, let longitude = photo.metadata.longitude {
            embedded = try? GeoCoordinate(latitude: latitude, longitude: longitude)
        } else {
            embedded = nil
        }
        return PhotoMapPosition(coordinate: embedded, basis: embedded == nil ? .unknown : .embedded,
            hasStaleReview: staleReview, hasStaleProposal: staleProposal)
    }
}
