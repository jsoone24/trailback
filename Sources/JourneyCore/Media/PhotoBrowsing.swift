import Foundation

/// 모든 사진's date filter: every photo, one month's, or one day's.
public enum PhotoDateMode: String, CaseIterable, Sendable { case all, month, day }

/// The photos taken on one local day (`PhotoCaptureDisplay.dayKey`), or with no date ("undated").
public struct PhotoDay: Identifiable, Sendable {
    public let id: String
    public let photos: [PhotoRecord]
    public init(id: String, photos: [PhotoRecord]) { self.id = id; self.photos = photos }
    public var title: String { PhotoBrowsing.dayTitle(id) }
}

/// The photo browser's rules (모든 사진, a source, a day, the photos just added), the same on every screen:
/// what is in the list, in which order, grouped by day, and the words around it.
public enum PhotoBrowsing {
    /// What the photo list is narrowed to now, as plain values, so photos can be tested off the main thread.
    public struct Scope: Sendable {
        public let importSelection: Set<UUID>?
        public let navigation: String?
        public let dateMode: PhotoDateMode
        public let calendarDayKey: String?
        public let display: PhotoCaptureDisplayIndex

        public init(importSelection: Set<UUID>?, navigation: String?, dateMode: PhotoDateMode, calendarDayKey: String?, display: PhotoCaptureDisplayIndex) {
            self.importSelection = importSelection; self.navigation = navigation; self.dateMode = dateMode
            self.calendarDayKey = calendarDayKey; self.display = display
        }

        public func contains(_ photo: PhotoRecord) -> Bool {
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

    /// The photos in `scope` that match `search` (file path, a named subject, the camera, a reviewed
    /// description, or a meaning match from `semanticMatches`), in browsing order.
    public static func filtered(_ photos: [PhotoRecord], scope: Scope, search: String, subjects: [UUID: [PhotoSubject]],
                                contentIndex: PhotoContentIndex, semanticMatches: Set<UUID> = []) -> [PhotoRecord] {
        // Every photo is tested by itself against values read here once: runs of the library side by side,
        // each with its own memo of camera models (a model often repeats across a folder), and the sort
        // keys read with them. The result is sorted afterwards (`browsingOrder`), so the runs' order changes nothing.
        let display = scope.display
        let part = max(2_048, photos.count / (RoutingTuning.workers * 4) + 1)
        let parts = stride(from: 0, to: photos.count, by: part).map { $0..<min($0 + part, photos.count) }
        let kept = ParallelWork.mapInOrder(parts) { range -> [(key: String, photo: PhotoRecord)] in
            var cameraMatches: [String: Bool] = [:]
            return photos[range].compactMap { photo in
                func shown() -> Bool {
                    guard scope.contains(photo) else { return false }
                    if search.isEmpty || photo.relativePath.localizedStandardContains(search) { return true }
                    if subjects[photo.id]?.contains(where: { $0.name.localizedStandardContains(search) }) == true { return true }
                    if let camera = photo.metadata.camera {
                        let matches: Bool
                        if let saved = cameraMatches[camera] { matches = saved }
                        else { matches = camera.localizedStandardContains(search); cameraMatches[camera] = matches }
                        if matches { return true }
                    }
                    return semanticMatches.contains(photo.id) || (contentIndex.count > 0 && contentIndex.matches(photoID: photo.id, query: search))
                }
                return shown() ? (display.value(for: photo.id)?.sortKey ?? "9999", photo) : nil
            }
        }.flatMap { $0 }
        return browsingOrder(kept)
    }

    /// `kept` sorted by capture key, then path, as one stable sort of it gives: runs of it are sorted side
    /// by side, then neighbouring runs merged side by side, a level at a time, the earlier run first on a
    /// tie. Fewer than two runs' worth (and `width` 1) sorts here in one go.
    public static func browsingOrder(_ kept: [(key: String, photo: PhotoRecord)], width: Int = RoutingTuning.workers,
                                     minimum: Int = 2_048) -> [PhotoRecord] {
        func before(_ a: (key: String, photo: PhotoRecord), _ b: (key: String, photo: PhotoRecord)) -> Bool {
            (a.key, a.photo.relativePath) < (b.key, b.photo.relativePath)
        }
        let part = max(minimum, kept.count / (max(1, width) * 4) + 1)
        guard width > 1, kept.count > part else { return kept.sorted(by: before).map(\.photo) }
        var runs = ParallelWork.mapInOrder(stride(from: 0, to: kept.count, by: part).map { $0..<min($0 + part, kept.count) }, width: width) {
            kept[$0].sorted(by: before)
        }
        while runs.count > 1 {
            let level = runs
            runs = ParallelWork.mapInOrder(Array(stride(from: 0, to: level.count, by: 2)), width: width) { first in
                guard first + 1 < level.count else { return level[first] }
                let left = level[first], right = level[first + 1]
                var merged: [(key: String, photo: PhotoRecord)] = []
                merged.reserveCapacity(left.count + right.count)
                var l = 0, r = 0
                while l < left.count, r < right.count {
                    if before(right[r], left[l]) { merged.append(right[r]); r += 1 } else { merged.append(left[l]); l += 1 }
                }
                merged += left[l...]; merged += right[r...]
                return merged
            }
        }
        return runs[0].map(\.photo)
    }

    /// The photos `photos` shows: with RAW+JPEG as one, a pair counts once unless its two files differ in time.
    public static func shown(_ photos: [PhotoRecord], relationships: PhotoRelationships, display: PhotoCaptureDisplayIndex,
                             groupsRAWCompanions: Bool) -> [PhotoRecord] {
        guard groupsRAWCompanions else { return photos }
        let visibleIDs = Set(photos.map(\.id))
        return photos.filter { photo in
            let representative = relationships.representativeID(for: photo.id)
            if representative == photo.id || !visibleIDs.contains(representative) { return true }
            return display.hasDifferentTimeOrBasis(photo.id, representative)
        }
    }

    /// The photos by the day they were taken, earliest first, undated last.
    public static func days(_ photos: [PhotoRecord], display: PhotoCaptureDisplayIndex) -> [PhotoDay] {
        Dictionary(grouping: photos, by: { display.value(for:$0.id)?.dayKey ?? "undated" }).map { PhotoDay(id: $0.key, photos: $0.value) }.sorted { $0.id < $1.id }
    }

    /// A day's heading: "2026년 6월 14일", or 날짜 없음.
    public static func dayTitle(_ key: String) -> String {
        guard key != "undated" else { return String(localized: "날짜 없음") }
        let parser = DateFormatter()
        parser.locale = Locale(identifier: "en_US_POSIX")
        parser.timeZone = TimeZone(secondsFromGMT: 0)
        parser.dateFormat = "yyyy-MM-dd"
        guard let date = parser.date(from: key) else { return key }
        let display = DateFormatter()
        display.timeZone = TimeZone(secondsFromGMT: 0)
        display.locale = AppLanguage.locale
        display.dateStyle = .long
        return display.string(from: date)
    }

    /// "사진 1,234장".
    public static func photoCount(_ count: Int) -> String { AppLanguage.photos(TripStatistics.grouped(count), prefixed: true) }

    /// The photo browser's count line: photos as shown, RAW+JPEG once. The linked files are counted
    /// behind the line.
    public static func summary(photos: Int, files: Int) -> (line: String, help: String) {
        (photoCount(photos), String(localized: "연결된 파일 \(String(describing: TripStatistics.grouped(files)))개 · 원본은 원래 폴더에 그대로 둡니다"))
    }

    /// The line under a photo tile that says its time was not the camera's: set by the owner, or worked out by the app.
    public static func timeNote(_ basis: PhotoCaptureDisplay.Basis?) -> String? {
        switch basis {
        case .humanReported: String(localized: "시각 직접 지정")
        case .inferred: String(localized: "추정 시각")
        default: nil
        }
    }

    /// A tile's "내용이 같은 사진 3개".
    public static func duplicateNote(_ count: Int) -> String? {
        count > 0 ? String(localized: "내용이 같은 사진 \(count)개") : nil
    }
}
