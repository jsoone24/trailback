import Foundation
import JourneyCore

@MainActor
enum PhotoWatchPreferences {
    private static let key = "photoSourceWatchApprovalsV1"
    static func read() -> [PhotoSourceWatchApproval] {
        guard let data = UserDefaults.standard.data(forKey: key), data.count <= 4_194_304,
              let values = try? JSONDecoder().decode([PhotoSourceWatchApproval].self, from: data), values.count <= 512 else { return [] }
        return values
    }
    static func save(_ approval: PhotoSourceWatchApproval) throws {
        var values = read().filter { $0.libraryKey != approval.libraryKey || $0.sourceID != approval.sourceID }
        values.append(approval)
        guard values.count <= 512 else { throw LibraryError.sourceRelink(String(localized: "자동 추가할 사진 폴더는 이 Mac에 최대512개까지 저장할 수 있습니다.")) }
        UserDefaults.standard.set(try JSONEncoder().encode(values), forKey: key)
    }
    static func remove(libraryKey: String, sourceID: UUID) {
        let values = read().filter { $0.libraryKey != libraryKey || $0.sourceID != sourceID }
        if let data = try? JSONEncoder().encode(values) { UserDefaults.standard.set(data, forKey: key) }
    }
}
