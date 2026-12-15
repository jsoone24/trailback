import Foundation

public enum BookLayout: String, CaseIterable, Codable, Sendable {
    case journal, photobook
}

public struct BookChapter: Identifiable, Sendable {
    public var id: UUID { day.id }
    public let day: JournalDay
    public let revision: JournalRevision
    public let captions: [UUID: String]
    /// The day's location records for its route figure; empty when the book has no map.
    var recorded = BookRouteFigure.Recorded()
    /// The day's number in the trip, which gives its map lines the app map's day colour.
    var dayNumber: Int? = nil

    /// A day with hundreds of photos is not a readable chapter and cannot fit one PDF.
    public static let photoLimit = 40
    /// The chapter's photos, in journal order. A longer day is thinned evenly,
    /// always keeping its first and last photo; the journal itself is unchanged.
    public var photoIDs: [UUID] { Self.spread(revision.photoIDs, limit: Self.photoLimit) }
    public var omittedPhotoCount: Int { revision.photoIDs.count - photoIDs.count }

    static func spread(_ ids: [UUID], limit: Int) -> [UUID] {
        guard limit >= 2, ids.count > limit else { return ids }
        let step = Double(ids.count - 1) / Double(limit - 1)
        return (0..<limit).map { ids[Int((Double($0) * step).rounded())] }
    }
}

/// Journal values are frozen here. Pixel content is checked separately at export time.
public struct BookSnapshot: Identifiable, Sendable {
    public let id: UUID
    public let title: String
    public let layout: BookLayout
    public let includesMap: Bool
    public let createdAt: Date
    public let chapters: [BookChapter]
    /// The maps the book prints, made once when the book is prepared; empty without a map.
    var maps: [BookMapPlan] = []

    /// The most photos one book prints (and the most captions it keeps). A 35-day trip with a full day
    /// of photos every day (1,400) fits; at about 0.36 MB a printed journal photo, 2,000 photos stay
    /// under the renderer's byte limit.
    public static let photoLimit = 2000

    /// Stops a book that cannot be made before anything is read or printed: more photos than one book
    /// prints, or a photo book that would need more pages than the renderer makes.
    static func checkSize(layout: BookLayout, chapters: [BookChapter]) throws {
        guard chapters.reduce(0, { $0 + $1.photoIDs.count }) <= photoLimit,
              BookPDFRenderer.estimatedPages(layout: layout, chapters: chapters) <= BookPDFRenderer.pageLimit else {
            throw BookExportError.limit
        }
    }
}

public enum BookExportError: LocalizedError {
    case invalid(String), limit, font, image, changed, unavailable
    public var errorDescription: String? {
        switch self {
        case .invalid(let reason): reason
        case .limit: String(localized: "한 번에 내보낼 수 있는 분량을 넘었습니다. 날짜나 사진 수를 줄여주세요.")
        case .font: String(localized: "PDF용 Pretendard 글꼴을 읽을 수 없습니다. 앱 설치를 확인하세요.")
        case .image: String(localized: "사진을 출력용 이미지로 변환하지 못했습니다.")
        case .changed: String(localized: "원본이 바뀌어 사진을 제외했습니다. 보관함에서 원본을 확인하세요.")
        case .unavailable: String(localized: "원본을 읽을 수 없어 사진을 제외했습니다. 원본 드라이브 연결과 접근 권한을 확인하세요.")
        }
    }
}

public extension BookChapter {
    /// The day's own title for its chapter: a title the app made ("<trip> · 3일차 · <date>") reads "3일차",
    /// and one that only repeats the trip and the date is nil. A title the owner wrote prints as written.
    static func title(_ title: String, tripTitle: String, day: JournalDay) -> String? {
        let prefix = tripTitle + " · "
        guard !tripTitle.isEmpty, title.hasPrefix(prefix) else { return title.isEmpty ? nil : title }
        var rest = String(title.dropFirst(prefix.count))
        for date in [day.day, day.displayDate] where rest.hasSuffix(" · " + date) { rest = String(rest.dropLast(date.count + 3)) }
        // The saved "3일차" reads in the reader's language.
        if rest.hasSuffix("일차"), case let number = String(rest.dropLast(2)), !number.isEmpty, number.allSatisfy({ $0.isASCII && $0.isNumber }) {
            return String(localized: "\(String(describing: number))일차")
        }
        return rest.isEmpty || rest == day.day || rest == day.displayDate ? nil : rest
    }
}
