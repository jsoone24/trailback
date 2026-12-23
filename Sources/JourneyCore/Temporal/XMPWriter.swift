import Foundation
#if canImport(FoundationXML)
import FoundationXML
#endif

public enum XMPWriter {
    public static func sidecar(photo: PhotoRecord, time: CameraClock.Resolution, clockRevision: ClockRevision?, location: PhotoLocationRevision?) throws -> Data {
        var values: [String: String] = [
            "journey:photoID": photo.id.uuidString,
            "journey:sourceID": photo.sourceID.uuidString,
            "journey:originalPath": photo.relativePath,
            "journey:originalWallTime": photo.metadata.capturedAt ?? "unknown",
            "journey:originalOffset": photo.metadata.timezoneOffset ?? "unknown",
            "journey:timeBasis": time.timeBasis,
            "journey:clockRevision": clockRevision?.id.uuidString ?? "embedded",
            "journey:originalSHA256": photo.contentDigest ?? "not recorded"
        ]
        if clockRevision?.parameters?.isEstimate == true, let estimated = time.corrected {
            // An inferred time is not the capture time: it never fills the standard date fields.
            values["journey:estimatedCaptureTime"] = ISO8601DateFormatter().string(from: estimated)
            values["journey:estimatedCaptureTimeIsObservation"] = "false"
            values["journey:timeReason"] = clockRevision?.reason
        } else if let corrected = time.corrected {
            let iso = ISO8601DateFormatter().string(from: corrected)
            values["exif:DateTimeOriginal"] = iso
            values["xmp:CreateDate"] = iso
        }
        // The standard EXIF fields carry an observed or owner-placed location only. Keep
        // valid original coordinates separately so a correction is auditable.
        if let latitude = photo.metadata.latitude, let longitude = photo.metadata.longitude,
           let original = try? GeoCoordinate(latitude: latitude, longitude: longitude) {
            values["journey:originalGPSLatitude"] = String(original.latitude)
            values["journey:originalGPSLongitude"] = String(original.longitude)
        }
        if let anchor = location?.manualAnchor {
            values["journey:locationStatus"] = "human-place-anchor"
            if !anchor.placeName.isEmpty { values["journey:placeName"] = anchor.placeName }
            values["journey:locationReason"] = anchor.reason
            values["journey:locationRevision"] = location?.id.uuidString
            values["journey:locationKind"] = "human-association-not-sensor-GPS"
            if let reference = anchor.aiExplanation {
                values["journey:aiExplanationReview"] = reference.reviewID.uuidString
                values["journey:aiExplanationReviewSHA256"] = reference.reviewSHA256
                values["journey:aiExplanationResponseSHA256"] = reference.responseSHA256
                values["journey:aiExplanationModel"] = reference.model
            }
            values["journey:radiusMeters"] = anchor.radiusMeters.map { String($0) } ?? "unknown"
            if let place = anchor.mapPlace {
                values["journey:mapPlaceDataset"] = place.datasetID.uuidString
                values["journey:mapPlaceDatasetSHA256"] = place.datasetSHA256
                values["journey:mapPlaceNode"] = place.nodeID.map { String($0) }
                values["journey:mapPlaceWay"] = place.wayID.map { String($0) }
                values["journey:mapPlaceName"] = place.name
                values["journey:mapPlaceCategory"] = place.category
                values["journey:mapPlaceMethod"] = place.method
                values["journey:mapPlaceAttribution"] = place.attribution
                values["journey:mapPlaceLicense"] = place.licenseURL
            }
            if let coordinate = anchor.coordinate {
                values["exif:GPSLatitude"] = self.coordinate(coordinate.latitude, latitude: true)
                values["exif:GPSLongitude"] = self.coordinate(coordinate.longitude, latitude: false)
                values["exif:GPSMapDatum"] = "WGS-84"
            }
        } else if let estimate = location?.estimate {
            // An estimate (interpolated, in-flight, nearby photos) is not a GPS observation, so it
            // never fills the standard EXIF GPS fields; only an embedded fix can.
            if let lat = photo.metadata.latitude, let lon = photo.metadata.longitude,
               let original = try? GeoCoordinate(latitude: lat, longitude: lon) {
                values["exif:GPSLatitude"] = coordinate(original.latitude, latitude: true)
                values["exif:GPSLongitude"] = coordinate(original.longitude, latitude: false)
                values["exif:GPSMapDatum"] = "WGS-84"
            }
            values["journey:estimatedLatitude"] = String(estimate.coordinate.latitude)
            values["journey:estimatedLongitude"] = String(estimate.coordinate.longitude)
            values["journey:estimatedLocationIsGPSObservation"] = "false"
            values["journey:locationStatus"] = "user-accepted-derived-location"
            values["journey:locationKind"] = estimate.kind.rawValue
            values["journey:confidence"] = estimate.confidence
            values["journey:assumptions"] = estimate.assumptions?.joined(separator: "; ")
            values["journey:method"] = estimate.method
            if let parameters = estimate.parameters {
                values["journey:maximumInterpolationGapSeconds"] = String(parameters.maximumGap)
                values["journey:maximumInterpolationSpeedMetersPerSecond"] = String(parameters.maximumSpeed)
            }
            values["journey:radiusMeters"] = String(estimate.radiusMeters)
            values["journey:evidenceSource"] = estimate.sourceID.uuidString
            values["journey:evidencePoints"] = estimate.evidencePointIDs.map(\.uuidString).joined(separator: ",")
            values["journey:locationRevision"] = location?.id.uuidString
        } else if let lat = photo.metadata.latitude, let lon = photo.metadata.longitude,
                  let original = try? GeoCoordinate(latitude: lat, longitude: lon) {
            values["exif:GPSLatitude"] = coordinate(original.latitude, latitude: true)
            values["exif:GPSLongitude"] = coordinate(original.longitude, latitude: false)
            values["exif:GPSMapDatum"] = "WGS-84"
            values["journey:locationStatus"] = "original-embedded-metadata"
        }
        let attributes = values.sorted { $0.key < $1.key }.map { "  \($0.key)=\"\(escape($0.value))\"" }.joined(separator: "\n")
        let xml = """
        <?xml version="1.0" encoding="UTF-8"?>
        <x:xmpmeta xmlns:x="adobe:ns:meta/">
        <rdf:RDF xmlns:rdf="http://www.w3.org/1999/02/22-rdf-syntax-ns#">
        <rdf:Description rdf:about="" xmlns:exif="http://ns.adobe.com/exif/1.0/" xmlns:xmp="http://ns.adobe.com/xap/1.0/" xmlns:journey="urn:journey:archive:1.0:"
        \(attributes)/>
        </rdf:RDF></x:xmpmeta>
        """
        let data = Data(xml.utf8)
        guard XMLInput.parser(data).parse() else { throw LibraryError.temporal(String(localized: "XMP 파일의 문서 구조를 확인하지 못해 내보내지 않았습니다.")) }
        return data
    }
    private static func coordinate(_ value: Double, latitude: Bool) -> String {
        var degrees = Int(abs(value))
        var minutes = ((abs(value) - Double(degrees)) * 60 * 100_000_000).rounded() / 100_000_000
        if minutes >= 60 { degrees += 1; minutes = 0 }
        let direction = latitude ? (value < 0 ? "S" : "N") : (value < 0 ? "W" : "E")
        return String(format: "%d,%.8f%@", locale: Locale(identifier: "en_US_POSIX"), degrees, minutes, direction)
    }
    private static func escape(_ value: String) -> String {
        let scalars = value.unicodeScalars.filter { [9, 10, 13].contains($0.value) || (0x20...0xD7FF).contains($0.value) || (0xE000...0xFFFD).contains($0.value) || (0x10000...0x10FFFF).contains($0.value) }
        return String(String.UnicodeScalarView(scalars)).replacingOccurrences(of: "&", with: "&amp;").replacingOccurrences(of: "<", with: "&lt;")
            .replacingOccurrences(of: ">", with: "&gt;").replacingOccurrences(of: "\"", with: "&quot;").replacingOccurrences(of: "'", with: "&apos;")
    }
}
