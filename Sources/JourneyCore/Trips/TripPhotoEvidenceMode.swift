import Foundation

public enum TripPhotoEvidenceMode: Sendable, Equatable {
    case keepLinkedSources
    case exifGPS
    case exifGPSAndHumanPlaces
    case exifGPSAndCorrections
}
