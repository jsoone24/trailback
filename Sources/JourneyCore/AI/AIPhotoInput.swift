import Foundation
import Crypto

public enum AIPhotoImageSource: Hashable, Sendable { case original, storedPreview }

public enum AIPhotoError: Error, LocalizedError, Equatable, Sendable {
    case photoUnavailable, previewUnavailable, changedOriginal, invalidImage, invalidContext, invalidResponse, staleInput, resourceLimited(String)
    public var errorDescription: String? {
        switch self {
        case .photoUnavailable: String(localized: "원본 사진에 연결할 수 없습니다. 사진 폴더를 다시 연결하세요.")
        case .previewUnavailable: String(localized: "읽을 수 있는 저장 미리보기가 없습니다. 원본 폴더를 다시 연결하세요.")
        case .changedOriginal: String(localized: "가져온 뒤 원본이 바뀌었습니다. 사진을 확인한 후 다시 가져오세요.")
        case .invalidImage: String(localized: "이 사진에서 분석용 이미지를 만들 수 없습니다. 원본 형식과 파일 상태를 확인하세요.")
        case .invalidContext: String(localized: "분석할 사진과 여행 자료를 다시 선택하세요.")
        case .invalidResponse: String(localized: "모델의 응답 형식이나 근거가 맞지 않습니다. 원문은 분석 기록에서 확인할 수 있습니다.")
        case .staleInput: String(localized: "사진·시간·여행 자료가 바뀌었습니다. 현재 자료로 새 분석을 준비하세요.")
        case .resourceLimited(let reason): String(localized: "안전한 실행 여유를 확인하지 못해 분석을 대기합니다. \(String(describing: reason))")
        }
    }
}

public struct AIPhotoContext: Codable, Equatable, Sendable {
    public struct Trip: Codable, Equatable, Sendable {
        public let id: UUID
        public let revisionID: UUID
        public let title: String
        public let start: Date
        public let end: Date
        public let timeZoneID: String
    }
    public struct Neighbor: Codable, Equatable, Sendable {
        public let photoID: UUID
        public let correctedTime: Date?
        public let coordinate: GeoCoordinate?
        public let locationBasis: TripPhotoMoment.LocationBasis
    }
    public struct Observation: Codable, Equatable, Sendable {
        public let id: UUID
        public let sourceID: UUID
        public let segmentSHA256: String
        public let timestamp: Date
        public let coordinate: GeoCoordinate
        public let accuracyMeters: Double?
        public let origin: TrackObservation.Origin
    }
    public let version: String
    public let photoID: UUID
    public let originalSHA256: String
    public let imageSHA256: String
    public let imageWidth: Int
    public let imageHeight: Int
    public let recordedTime: String?
    public let recordedUTCOffset: String?
    public let correctedTime: Date?
    public let timeBasis: String
    public let clockRevisionID: UUID?
    public let locationRevisionID: UUID?
    public let coordinate: GeoCoordinate?
    public let locationBasis: TripPhotoMoment.LocationBasis
    public let trip: Trip?
    public let nearbyPhotos: [Neighbor]
    public let observations: [Observation]
    public let limits: [String]
    /// When present, originalSHA256 identifies the import, not a fresh read of the original.
    public var storedPreviewSHA256: String? = nil
    public var imageSource: AIPhotoImageSource { storedPreviewSHA256 == nil ? .original : .storedPreview }
    public var manualAnchor: ManualPhotoAnchor? = nil
    public var mapPlaceCandidates: [PhotoMapPlaceReference]? = nil

    public var mapPlaceCandidateIDs: [String] { (mapPlaceCandidates ?? []).indices.map { "place-\($0+1)" } }
    public func mapPlace(for candidateID:String) -> PhotoMapPlaceReference? {
        guard candidateID.hasPrefix("place-"), let number = Int(candidateID.dropFirst(6)), candidateID == "place-\(number)",
              let candidates = mapPlaceCandidates, !candidates.isEmpty, (1...candidates.count).contains(number) else { return nil }
        return candidates[number-1]
    }

    public func canonicalData() throws -> Data {
        let encoder = JSONEncoder(); encoder.outputFormatting = [.sortedKeys]; encoder.dateEncodingStrategy = .millisecondsSince1970
        return try encoder.encode(self)
    }
}

public struct AIPhotoInput: Sendable {
    public let imageJPEG: Data
    public let context: AIPhotoContext
    public let fingerprint: String
    init(imageJPEG: Data, context: AIPhotoContext) throws {
        self.imageJPEG = imageJPEG; self.context = context
        self.fingerprint = AIContentDigest.sha256(try context.canonicalData())
    }
}

enum AIContentDigest {
    /// The lower-case hex of the SHA-256. Written without `String(format:)`: a digest of a small value is asked for
    /// thousands of times in one call (one per photo of a day), and 32 formatted strings each made it cost more than the hash.
    static func sha256(_ data: Data) -> String { hex(SHA256.hash(data: data)) }
    static func hex<Bytes: Sequence>(_ bytes: Bytes) -> String where Bytes.Element == UInt8 {
        let digits = Array("0123456789abcdef".utf8)
        var out = [UInt8](); out.reserveCapacity(64)
        for byte in bytes { out.append(digits[Int(byte >> 4)]); out.append(digits[Int(byte & 15)]) }
        return String(decoding: out, as: UTF8.self)
    }
}
