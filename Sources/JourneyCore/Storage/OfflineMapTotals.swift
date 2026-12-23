import Foundation

/// Settings' 오프라인 지도 summary: the areas 경로 다시 찾기 fetched on its own, which can be cleared, and
/// the files the owner imported, which stay.
public struct OfflineMapTotals: Equatable, Sendable {
    public struct Total: Equatable, Sendable {
        public var count = 0
        public var bytes: Int64 = 0
        public init() {}
        public init(count: Int, bytes: Int64) { self.count = count; self.bytes = bytes }
    }
    public let automatic: Total
    public let imported: Total

    public init(_ areas: [RetainedNetworkSummary]) {
        var automatic = Total(), imported = Total()
        for area in areas {
            if area.isAutomatic { automatic.count += 1; automatic.bytes += area.bytes }
            else { imported.count += 1; imported.bytes += area.bytes }
        }
        self.automatic = automatic; self.imported = imported
    }

    /// "1.2MB", "12.1GB" from a thousand megabytes up, or "0.1MB 미만" for a size that would read as nothing.
    public static func megabytes(_ bytes: Int64) -> String {
        if bytes > 0 && bytes < 100_000 { return String(localized: "0.1MB 미만") }
        return bytes >= 1000 * 1_048_576 ? String(format: "%.1fGB", Double(bytes) / 1_073_741_824) : String(format: "%.1fMB", Double(bytes) / 1_048_576)
    }
    /// "120곳 · 512.0MB".
    public static func line(_ total: Total, unit: String) -> String {
        guard AppLanguage.isEnglish else { return "\(TripStatistics.grouped(total.count))\(unit) · \(megabytes(total.bytes))" }
        return "\(TripStatistics.grouped(total.count)) \(AppLanguage.shown(unit)) · \(megabytes(total.bytes))"
    }
}

/// Settings' lines about the offline map and the place store: which one is in use and how big it is
/// (`JourneySettingsView`), and the stores this computer knows.
public enum OfflineMapSettings {
    public struct Choice: Identifiable, Sendable, Equatable {
        public let path: String, label: String
        public var id: String { path }
        public init(_ url: URL) {
            path = url.path
            let folder = url.deletingLastPathComponent()
            let parts = folder.pathComponents
            if url.path == OfflineRoadStore.macLocation.path { label = String(localized: "이 Mac") }
            else if parts.count >= 3, parts[1] == "Volumes" { label = parts.count > 3 ? "\(parts[2]) › \(folder.lastPathComponent)" : parts[2] }
            else {
                // "~/osm" for a folder in the home folder, as `abbreviatingWithTildeInPath` writes it.
                let home = FileManager.default.homeDirectoryForCurrentUser.path
                label = folder.path == home ? "~" : folder.path.hasPrefix(home + "/") ? "~" + folder.path.dropFirst(home.count) : folder.path
            }
        }
    }

    /// Which offline map is in use, read off the main thread: opening one reads its drive.
    public static func roadSummary(chosen: String) -> (summary: String, choices: [Choice]) {
        let known = OfflineRoadStore.knownLocations()
        let choices = known.map(Choice.init)
        guard !known.isEmpty || !chosen.isEmpty else { return (String(localized: "만들어 두지 않음"), choices) }
        let ordered = chosen.isEmpty ? known : [URL(fileURLWithPath: chosen)] + known.filter { $0.path != chosen }
        var problem: OfflineRoadStore.Unavailable?
        for url in ordered {
            do { let store = try OfflineRoadStore.open(url); return (summary(osmBase: store.osmBase, bytes: store.sizeBytes), choices) }
            catch { problem = problem ?? (error as? OfflineRoadStore.Unavailable) ?? .io }
        }
        return (summary(of: problem ?? .missing), choices)
    }

    /// Which place store is in use, read off the main thread like the offline map.
    public static func placeSummary(chosen requested: String) -> String {
        // A launch that goes without the stores does not ask about the chosen one either.
        let chosen = OfflineStoreAccess.launchedWithoutStores ? "" : requested
        let known = OfflinePlaceStore.knownLocations()
        // None was ever made or chosen for this Mac: said as for the offline map, not as a drive that is not connected.
        guard !known.isEmpty || !chosen.isEmpty else { return String(localized: "만들어 두지 않음") }
        let ordered = chosen.isEmpty ? known : [URL(fileURLWithPath: chosen)] + known.filter { $0.path != chosen }
        var problem: OfflineRoadStore.Unavailable?
        for url in ordered {
            do {
                let store = try OfflinePlaceStore.open(url)
                return summary(osmBase: store.osmBase, bytes: store.sizeBytes)
            } catch {
                let reason: OfflineRoadStore.Unavailable = switch error as? OfflinePlaceStore.Unavailable {
                case .missing: .missing
                case .permission: .permission
                case .incomplete: .incomplete
                default: .io
                }
                problem = problem ?? reason
            }
        }
        return summary(of: problem ?? .missing)
    }

    /// "사용 중 · 2025-01-01 자료 · 12GB"
    static func summary(osmBase: String, bytes: Int64) -> String {
        let date = osmBase.count >= 10 ? String(localized: " · \(String(osmBase.prefix(10))) 자료") : ""
        let size = Double(bytes) / 1e9
        let sizeText = size >= 10 ? String(format: "%.0fGB", size) : String(format: "%.1fGB", size)
        return String(localized: "사용 중\(String(describing: date)) · \(String(describing: sizeText))")
    }
    static func summary(of problem: OfflineRoadStore.Unavailable) -> String {
        switch problem {
        case .missing: String(localized: "연결되지 않음")
        case .permission: String(localized: "읽기 허용 필요 · 시스템 설정 › 개인정보 보호 및 보안 › 파일 및 폴더")
        case .incomplete: String(localized: "만들기가 끝나지 않음")
        case .notAStore, .io: String(localized: "읽을 수 없음")
        }
    }
}

/// What Settings says about the model that reads photos (`JourneySettingsView.modelNotice`).
public enum LocalAISettingsText {
    /// What happens when the chosen model cannot be used: nothing is read, and another model is never picked on the owner's behalf.
    public static func modelNotice(installed: [String]?, chosen: String) -> String? {
        guard let installed else {
            return String(localized: "Ollama가 실행 중이 아니어서 설치된 모델을 확인하지 못했습니다. 그동안 사진 장면은 읽지 않습니다.")
        }
        let model = chosen.isEmpty ? LocalPhotoPlaceJudge.defaultModel : chosen
        guard !installed.contains(model) else { return nil }
        if !chosen.isEmpty, installed.contains(LocalPhotoPlaceJudge.defaultModel) {
            return String(localized: "\(String(describing: chosen)) 모델이 설치되어 있지 않아 \(String(describing: LocalPhotoPlaceJudge.defaultModel)) 모델로 읽습니다.")
        }
        return String(localized: "\(String(describing: model)) 모델이 이 Mac에 없어 사진 장면을 읽지 않습니다. Ollama에 설치하거나 위에서 설치된 다른 모델을 고르세요.")
    }
}
