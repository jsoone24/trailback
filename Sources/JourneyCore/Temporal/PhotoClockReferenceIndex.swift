import Foundation

/// Metadata-only browsing aid. A match is not evidence that two photos share a capture instant.
public struct PhotoClockReferenceIndex: Sendable {
    public struct Candidate: Identifiable, Sendable {
        public enum Basis: Sendable { case embedded, corrected, humanReported }
        public var id: UUID { photo.id }
        public let photo: PhotoRecord
        public let correctedTime: Date
        public let clockRevisionID: UUID?
        public let basis: Basis
    }
    public struct Page: Sendable {
        public let matches: [Candidate]
        public let totalMatches: Int
    }
    private struct Entry: Sendable {
        let candidate: Candidate
        let searchText: String
    }
    private let entries: [Entry]
    public var count: Int { entries.count }
    public var photoIDs: Set<UUID> { Set(entries.map { $0.candidate.id }) }
    var candidates: [Candidate] { entries.map(\.candidate) }

    public init(photos: [PhotoRecord], clockRevisions: [ClockRevision], excludingPhotoID: UUID, timeZoneID: String) throws {
        guard let zone = TimeZone(identifier:timeZoneID) else { throw LibraryError.temporal(String(localized: "기준 사진을 표시할 시간대를 확인하세요.")) }
        var calendar = Calendar(identifier:.gregorian); calendar.timeZone = zone
        let revisions = clockRevisions.reduce(into:[UUID:ClockRevision]()) { $0[$1.photoID] = $1 }
        let kept = photos.filter { $0.id != excludingPhotoID }
        // Each photo's entry stands alone: worked out in runs of photos, all runs at once.
        let run = max(256, kept.count / (RoutingTuning.workers * 4) + 1)
        let values = try ParallelWork.orderedMap(Array(stride(from:0,to:kept.count,by:run))) { first -> [Entry] in
            let formatter = DateFormatter()
            formatter.calendar = calendar
            formatter.locale = Locale(identifier:"en_US_POSIX"); formatter.timeZone = zone; formatter.dateFormat = "yyyy-MM-dd HH:mm:ss"
            return kept[first..<min(first + run,kept.count)].compactMap { photo -> Entry? in
                let revision = revisions[photo.id], parameters = revision?.parameters
                // An inferred time is not a reference another photo's clock can be set by.
                guard parameters?.isEstimate != true else { return nil }
                guard let resolved = try? CameraClock.resolve(photo.metadata,parameters:parameters),
                      let time = resolved.corrected, time.timeIntervalSince1970.isFinite,
                      (-62135596800..<253402300800).contains(time.timeIntervalSince1970) else { return nil }
                let components = calendar.dateComponents([.era,.year],from:time)
                guard components.era == 1, components.year.map({ (1...9999).contains($0) }) == true else { return nil }
                let basis: Candidate.Basis = parameters?.reportedCaptureTime != nil ? .humanReported : (parameters == nil ? .embedded : .corrected)
                let candidate = Candidate(photo:photo,correctedTime:time,clockRevisionID:revision?.id,basis:basis)
                let text = [photo.filename,photo.metadata.camera ?? "",photo.metadata.capturedAt ?? "",formatter.string(from:time)].joined(separator:" ")
                return Entry(candidate:candidate,searchText:Self.normalize(text))
            }
        }.flatMap { $0 }
        entries = values.sorted {
            $0.candidate.correctedTime == $1.candidate.correctedTime
                ? $0.candidate.id.uuidString < $1.candidate.id.uuidString
                : $0.candidate.correctedTime < $1.candidate.correctedTime
        }
    }

    public func search(query: String, offset: Int = 0, limit: Int = 20, restrictingTo photoIDs: Set<UUID>? = nil) throws -> Page {
        guard query.count <= 120, query.utf8.count <= 480, offset >= 0, (1...50).contains(limit) else {
            throw LibraryError.temporal(String(localized: "검색어는120자 이내로 입력하세요. 한 번에50장까지 볼 수 있습니다."))
        }
        let tokens = query.split(whereSeparator: { $0.isWhitespace }).map { Self.normalize(String($0)) }.filter { !$0.isEmpty }
        if !query.trimmingCharacters(in:.whitespacesAndNewlines).isEmpty && tokens.isEmpty { return Page(matches:[],totalMatches:0) }
        var matches:[Candidate] = [], count = 0
        for entry in entries where (photoIDs?.contains(entry.candidate.id) ?? true) && tokens.allSatisfy({ entry.searchText.contains($0) }) {
            try Task.checkCancellation()
            if count >= offset && matches.count < limit { matches.append(entry.candidate) }
            count += 1
        }
        return Page(matches:matches,totalMatches:count)
    }
    private static func normalize(_ text: String) -> String {
        let folded = text.folding(options:[.caseInsensitive,.diacriticInsensitive,.widthInsensitive],locale:Locale(identifier:"en_US_POSIX"))
        return String(folded.unicodeScalars.filter { CharacterSet.alphanumerics.contains($0) })
    }
}
