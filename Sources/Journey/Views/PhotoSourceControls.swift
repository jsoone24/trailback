import SwiftUI
import JourneyCore

/// A folder screen's header: whether the folder is connected, the one action that state calls for, and
/// whether new photos are added on their own. Everything else is in the folder's sidebar menu.
struct PhotoSourceControls: View {
    let source: SourceStatus
    let store: ArchiveStore

    var body: some View {
        let state = store.photoWatching.status(source.id)
        VStack(alignment: .trailing, spacing: 6) {
            Label(source.isAvailable ? String(localized: "연결됨") : String(localized: "폴더 연결 끊김"), systemImage: source.isAvailable ? "externaldrive" : "exclamationmark.triangle")
                .foregroundStyle(ArchiveTheme.supportingText)
            if source.isAvailable {
                Button("새 사진 가져오기", action: rescan)
            } else {
                Button("폴더 다시 연결…", action: relink)
            }
            if state.phase == .off {
                Button("자동 추가 켜기…", systemImage: "folder.badge.plus", action: enableWatching)
                    .disabled(!source.isAvailable)
                    .help(source.isAvailable ? String(localized: "이 Mac에서 사진 폴더를 허용하고 새 파일을 자동으로 추가합니다.") : String(localized: "사진 폴더를 먼저 다시 연결하세요."))
            } else if state.phase == .needsFolder, source.isAvailable {
                // The folder needs permission again: its fix stands where the state is said.
                Button("다시 허용…", systemImage: "exclamationmark.triangle", action: enableWatching)
                    .help(watchHelp(state))
            } else {
                Label(state.label, systemImage: state.phase == .needsFolder ? "exclamationmark.triangle" : "folder.badge.plus")
                    .foregroundStyle(ArchiveTheme.supportingText)
                    .help(watchHelp(state))
            }
        }
        .font(ArchiveFont.callout)
    }

    private func rescan() { store.rescan(source) }
    private func relink() { store.relink(source) }
    private func enableWatching() { store.photoWatching.enable(source) }

    /// What the automatic adding is doing, and where it is changed.
    private func watchHelp(_ state: PhotoWatchStatus) -> String {
        var lines = [state.message]
        if state.pending > 0 { lines.append(String(localized: "확인 대기 중인 파일 \(String(describing: state.pending))개")) }
        if state.added > 0 { lines.append(String(localized: "이번에 추가한 파일 \(String(describing: state.added))개")) }
        lines.append(String(localized: "앱이 열려 있는 동안 확인하며 원본은 그대로 둡니다. 끄거나 다시 허용하려면 사이드바에서 폴더를 오른쪽 클릭하세요."))
        return lines.joined(separator: "\n")
    }
}
