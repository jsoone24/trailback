import Foundation
import JourneyCore

enum WorldTimeZoneResource {
    /// Public asset only. A content-addressed expanded cache permits mmap lookup
    /// without keeping the expanded polygon buffer on the app's Swift heap.
    static let index: Result<WorldTimeZoneIndex, Error> = Result {
        guard let url = Bundle.module.url(forResource: "WorldTimeZones.jtz", withExtension: "lzfse", subdirectory: "TimeZones"),
              let manifestURL = Bundle.module.url(forResource: "Manifest", withExtension: "json", subdirectory: "TimeZones") else {
            throw LibraryError.temporal(String(localized: "전 세계 시간대 자료가 앱에 포함되지 않았습니다."))
        }
        return try WorldTimeZoneIndex.expanded(compressed: url, manifest: manifestURL)
    }
}
