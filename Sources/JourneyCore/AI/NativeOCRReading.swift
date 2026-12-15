import Foundation

public struct NativeOCRReading: Codable, Equatable, Sendable {
    public let imageSHA256: String
    public let configuration: NativeOCRConfiguration
    public let observations: [NativeOCRObservation]
    public let omittedCount: Int
    public let failure: String?

    public init(imageSHA256: String, configuration: NativeOCRConfiguration, observations: [NativeOCRObservation], omittedCount: Int, failure: String?) throws {
        guard imageSHA256.utf8.count == 64, imageSHA256.utf8.allSatisfy({ (48...57).contains($0) || (97...102).contains($0) }),
              observations.count <= NativeOCRConfiguration.maximumObservations, Set(observations.map(\.order)).count == observations.count,
              observations.reduce(0, { $0 + $1.text.utf8.count }) <= NativeOCRConfiguration.maximumTextBytes,
              (0...1_000_000).contains(omittedCount), failure.map({ !$0.isEmpty && $0.count <= 1000 && observations.isEmpty && omittedCount == 0 }) ?? true else { throw NativeOCRError.invalidInput }
        self.imageSHA256 = imageSHA256; self.configuration = configuration; self.observations = observations
        self.omittedCount = omittedCount; self.failure = failure
    }
    private enum CodingKeys: String, CodingKey { case imageSHA256, configuration, observations, omittedCount, failure }
    public init(from decoder: any Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        try self.init(imageSHA256: values.decode(String.self, forKey: .imageSHA256), configuration: values.decode(NativeOCRConfiguration.self, forKey: .configuration),
            observations: values.decode([NativeOCRObservation].self, forKey: .observations), omittedCount: values.decode(Int.self, forKey: .omittedCount), failure: values.decodeIfPresent(String.self, forKey: .failure))
    }
}
