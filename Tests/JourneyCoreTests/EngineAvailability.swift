import Foundation
@testable import JourneyCore

/// Tests that need a photo-comparison or text-recognition engine run on macOS (Vision) and, off macOS,
/// once an engine is registered for this system.
enum EngineAvailability {
    static var photoFeatures: Bool {
        #if canImport(Vision)
        true
        #else
        PhotoFeatureEngines.current != nil
        #endif
    }

    static var textRecognition: Bool {
        #if canImport(Vision)
        true
        #else
        TextRecognitionEngines.current != nil
        #endif
    }
}
