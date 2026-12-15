import Foundation
import JourneyCore

/// Settings' 오프라인 지도 summary: the areas 경로 다시 찾기 fetched on its own, which can be cleared, and
/// the files the owner imported, which stay.
struct OfflineMapTotals: Equatable {
    struct Total: Equatable {
        var count = 0
        var bytes: Int64 = 0
    }
    let automatic: Total
    let imported: Total

    init(_ areas: [RetainedNetworkSummary]) {
        var automatic = Total(), imported = Total()
        for area in areas {
            if area.isAutomatic { automatic.count += 1; automatic.bytes += area.bytes }
            else { imported.count += 1; imported.bytes += area.bytes }
        }
        self.automatic = automatic; self.imported = imported
    }

    /// "1.2MB", "12.1GB" from a thousand megabytes up, or "0.1MB 미만" for a size that would read as nothing.
    static func megabytes(_ bytes: Int64) -> String {
        if bytes > 0 && bytes < 100_000 { return String(localized: "0.1MB 미만") }
        return bytes >= 1000 * 1_048_576 ? String(format: "%.1fGB", Double(bytes) / 1_073_741_824) : String(format: "%.1fMB", Double(bytes) / 1_048_576)
    }
    /// "120곳 · 512.0MB".
    static func line(_ total: Total, unit: String) -> String {
        guard AppLanguage.isEnglish else { return "\(TripStatistics.grouped(total.count))\(unit) · \(megabytes(total.bytes))" }
        return "\(TripStatistics.grouped(total.count)) \(AppLanguage.shown(unit)) · \(megabytes(total.bytes))"
    }
}
