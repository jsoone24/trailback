import Foundation
import Testing
@testable import JourneyCore
@testable import Journey

/// 모든 사진's counts, the photo search prompt and Settings' 오프라인 지도 summary. Synthetic values only.
struct LibraryCountTextTests {
    @Test func photoCountsAreGroupedByThousands() {
        #expect(ArchiveText.photoCount(12_345) == "사진 12,345장")
        #expect(ArchiveText.photoCount(12) == "사진 12장")
    }

    @Test func theHeaderCountsPhotosAndKeepsFilesBehindTheLine() {
        let paired = ArchiveText.browseSummary(photos: 12_345, files: 12_389)
        #expect(paired.line == "사진 12,345장")
        #expect(paired.help.hasPrefix("연결된 파일 12,389개"))
        let single = ArchiveText.browseSummary(photos: 5, files: 5)
        #expect(single.line == "사진 5장" && single.help.hasPrefix("연결된 파일 5개"))
    }

    @Test func theSearchPromptNamesReviewedDescriptionsOnlyWhenThereAreSome() {
        #expect(ArchiveText.photoSearchPrompt(hasReviewedDescriptions: false) == "파일 이름·카메라·사진 속 장소 검색")
        #expect(ArchiveText.photoSearchPrompt(hasReviewedDescriptions: true) == "파일 이름·카메라·사진 속 장소·검토한 설명 검색")
    }

    @Test func offlineMapsSumAutomaticAreasApartFromImportedFiles() {
        let day = Date(timeIntervalSince1970: 1_700_000_000)
        let areas = [
            RetainedNetworkSummary(id: UUID(), title: "OSM 자동 1", importedAt: day, bytes: 1_048_576, isAutomatic: true),
            RetainedNetworkSummary(id: UUID(), title: "OSM 자동 2", importedAt: day, bytes: 524_288, isAutomatic: true),
            RetainedNetworkSummary(id: UUID(), title: "imported.osm", importedAt: day, bytes: 50_000, isAutomatic: false),
        ]
        let totals = OfflineMapTotals(areas)
        #expect(totals.automatic == .init(count: 2, bytes: 1_572_864))
        #expect(totals.imported == .init(count: 1, bytes: 50_000))
        #expect(OfflineMapTotals.line(totals.automatic, unit: "곳") == "2곳 · 1.5MB")
        #expect(OfflineMapTotals.line(totals.imported, unit: "개") == "1개 · 0.1MB 미만")
        #expect(OfflineMapTotals.megabytes(1000 * 1_048_576) == "1.0GB" && OfflineMapTotals.megabytes(999 * 1_048_576) == "999.0MB")
        #expect(OfflineMapTotals.megabytes(13_000_000_000) == "12.1GB")
        #expect(OfflineMapTotals([]).automatic.count == 0 && OfflineMapTotals([]).imported.count == 0)
    }
}
