import Foundation
import JourneyCore

enum AirportResource {
    static let airfieldAttribution = URL(string: "https://www.openstreetmap.org/copyright")!
    /// Optional runway and taxiway centerlines for one airport. No airfield extract ships with the app:
    /// with the two files absent this is a failure and callers show no reference lines. A build may add
    /// `Airports/AirfieldReference.json` (runway and taxiway ways taken from OpenStreetMap data) and
    /// `AirfieldManifest.json` (its byte count and SHA-256).
    static let airfield: Result<AirfieldReference, Error> = Result {
        guard let url = Bundle.module.url(forResource: "AirfieldReference", withExtension: "json", subdirectory: "Airports"),
              let manifestURL = Bundle.module.url(forResource: "AirfieldManifest", withExtension: "json", subdirectory: "Airports") else {
            throw LibraryError.temporal(String(localized: "공항 참고선 자료를 찾을 수 없습니다."))
        }
        struct Manifest: Decodable { let assetSHA256: String; let bytes: Int }
        let manifest = try JSONDecoder().decode(Manifest.self, from: Data(contentsOf: manifestURL))
        let data = try Data(contentsOf: url)
        guard data.count == manifest.bytes, FileDigest.sha256(data) == manifest.assetSHA256 else {
            throw LibraryError.temporal(String(localized: "공항 참고선 자료의 내용을 확인할 수 없습니다."))
        }
        return try AirfieldReference(data: data)
    }

    static let catalog: Result<AirportCatalog, Error> = Result {
        guard let url = Bundle.module.url(forResource: "Airports", withExtension: "json", subdirectory: "Airports"),
              let manifestURL = Bundle.module.url(forResource: "Manifest", withExtension: "json", subdirectory: "Airports") else {
            throw LibraryError.temporal(String(localized: "전 세계 공항 위치 자료가 앱에 포함되지 않았습니다."))
        }
        struct Manifest: Decodable { let assetSHA256: String; let bytes: Int }
        let manifest = try JSONDecoder().decode(Manifest.self, from: Data(contentsOf: manifestURL))
        let data = try Data(contentsOf: url)
        guard data.count == manifest.bytes, FileDigest.sha256(data) == manifest.assetSHA256 else {
            throw LibraryError.temporal(String(localized: "공항 위치 자료의 내용을 확인할 수 없습니다."))
        }
        return try AirportCatalog(data: data)
    }
}
