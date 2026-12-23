import Foundation
import JourneyCore

enum ArchiveDate {
    /// The core's words, as on every screen (`PhotoBrowsing.dayTitle`).
    static func title(_ key: String) -> String { PhotoBrowsing.dayTitle(key) }
}
