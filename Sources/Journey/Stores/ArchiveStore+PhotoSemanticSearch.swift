import Foundation
import JourneyCore

extension ArchiveStore {
    /// What the photo list is narrowed to now, as plain values, so photos can be tested off the main thread.
    struct PhotoScope {
        let importSelection: Set<UUID>?
        let navigation: String?
        let dateMode: PhotoDateMode
        let calendarDayKey: String?
        let display: PhotoCaptureDisplayIndex

        func contains(_ photo: PhotoRecord) -> Bool {
            if let importSelection, !importSelection.contains(photo.id) { return false }
            if navigation == "all", dateMode != .all {
                let key = display.value(for:photo.id)?.dayKey ?? "undated"
                return dateMode == .month ? key.hasPrefix(String((calendarDayKey ?? "").prefix(7))) && key != "undated" : key == calendarDayKey
            }
            if let navigation, navigation.hasPrefix("day:") { return (display.value(for:photo.id)?.dayKey ?? "undated") == String(navigation.dropFirst(4)) }
            if let navigation, navigation.hasPrefix("source:") { return photo.sourceID.uuidString == String(navigation.dropFirst(7)) }
            return true
        }
    }

    var photoScope: PhotoScope {
        PhotoScope(importSelection: importSelection, navigation: navigation, dateMode: photoDateMode,
                   calendarDayKey: calendarDayKey, display: photoCaptureDisplayIndex)
    }

    func photoIsInCurrentScope(_ photo: PhotoRecord) -> Bool { photoScope.contains(photo) }

    var scopedPhotoDescriptions: [PhotoContentDocument] {
        guard photoContentIndex.count > 0 else { return [] }
        let index = photoContentIndex
        let scope = photoScope
        return photos.filter(scope.contains).compactMap { index.document(for: $0.id) }.sorted { $0.photoID.uuidString < $1.photoID.uuidString }
    }

    var photoSemanticKey: PhotoSemanticSearchKey? {
        let query = search.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let libraryURL, !query.isEmpty,
              !["ai", "planner", "live", "knowledge", "journal", "routes", "trips", "evidence"].contains(navigation ?? "") else { return nil }
        let scope = [navigation ?? "all", photoDateMode.rawValue, calendarDayKey ?? ""].joined(separator: "/")
        return PhotoSemanticSearchKey(libraryURL: libraryURL, query: query, scope: scope, documents: scopedPhotoDescriptions)
    }

    var photoSemanticScopeTitle: String {
        if let navigation, navigation.hasPrefix("source:"), let source = snapshot?.sources.first(where: { "source:" + $0.id.uuidString == navigation }) { return source.record.name }
        if let navigation, navigation.hasPrefix("day:") { return String(navigation.dropFirst(4)) }
        if importSelection != nil { return String(localized: "이번에 추가한 사진") }
        return photoDateMode == .all ? String(localized: "모든 사진") : String(localized: "선택한 기간")
    }
}
