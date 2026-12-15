import SwiftUI

/// The window's one status line. While the library's task or 경로 다시 찾기's road matching runs, its bar
/// and stop control stay on the line, and a failure or what was just done takes the place of its words
/// beside them. Otherwise, in this order: a failure, what was just done (it leaves after a few seconds),
/// scene reading, what holds for the open trip, nothing.
struct ArchiveStatusView: View {
    let store: ArchiveStore
    /// Work whose bar and stop control the line keeps for as long as it runs.
    enum RunningWork: Equatable { case libraryTask, routeSearch }
    /// The library's task when it shows on this line, else a running 경로 다시 찾기, else nothing.
    @MainActor static func runningWork(of store: ArchiveStore) -> RunningWork? {
        if store.busyDisplay == .statusLine { return .libraryTask }
        return store.refineActivity.isEmpty ? nil : .routeSearch
    }
    static var sceneReadingHelp: String { String(localized: "이 Mac의 로컬 모델이 앱이 한가할 때 사진을 읽어, 무엇이 찍혔는지로 장소·이동 수단·명소를 파악합니다. 사진은 Mac 밖으로 보내지 않습니다. 설정에서 끌 수 있습니다.") }
    var body: some View {
        if store.snapshot != nil {
            VStack(spacing: 0) {
                Divider()
                HStack(spacing: 12) {
                    if let work = Self.runningWork(of: store) {
                        // One bar for counted and uncounted steps alike, so the words do not move between them.
                        ProgressView(value: work == .libraryTask
                            ? (store.progressIsDeterminate ? store.progress : nil)
                            : (store.refineDeterminate ? store.refineProgress : nil))
                            .controlSize(.small).frame(width: 90)
                        if let failure = store.currentStatusFailure {
                            Label(store.status, systemImage: "exclamationmark.triangle").lineLimit(1).truncationMode(.middle)
                            Button("자세히", action: store.showStatusFailure).buttonStyle(.link)
                                .help(failure.suggestion.isEmpty ? String(localized: "무엇이 잘못됐는지 봅니다") : failure.suggestion)
                        } else if !store.status.isEmpty, store.inPlaceEdits.followUp == nil {
                            Text(store.status).lineLimit(1).truncationMode(.middle)
                        } else if work == .libraryTask {
                            // A route step's line names its trip and says a percentage; the count behind it is in the help.
                            Text(store.activity).lineLimit(1).truncationMode(.middle)
                                .help(store.activityHelp?.help(for: store.activity) ?? "")
                        } else {
                            Text(store.refineActivity).lineLimit(1).truncationMode(.middle)
                                .help(store.refineActivityHelp?.help(for: store.refineActivity) ?? "")
                        }
                        if work == .routeSearch {
                            Button("멈추기", action: store.cancelRouteRefinement).buttonStyle(.link)
                        } else if store.canCancel {
                            Button("멈추기", action: store.cancel).buttonStyle(.link)
                        }
                    } else if let failure = store.currentStatusFailure {
                        Label(store.status, systemImage: "exclamationmark.triangle").lineLimit(1).truncationMode(.middle)
                        Button("자세히", action: store.showStatusFailure).buttonStyle(.link)
                            .help(failure.suggestion.isEmpty ? String(localized: "무엇이 잘못됐는지 봅니다") : failure.suggestion)
                    } else if store.inPlaceEdits.followUp != nil {
                        // An edit's follow-up question is asked where the edit was: this line stays quiet meanwhile.
                        Text(verbatim: " ").accessibilityHidden(true)
                    } else if !store.status.isEmpty {
                        Text(store.status).lineLimit(1).truncationMode(.middle)
                    } else if !store.sceneActivity.isEmpty {
                        Image(systemName: "eye").help(Self.sceneReadingHelp)
                        Text(store.sceneActivity).lineLimit(1).truncationMode(.middle).help(Self.sceneReadingHelp)
                        Button("일시정지", action: store.pauseBackgroundSceneReading).buttonStyle(.link)
                            .help("읽은 결과는 그대로 두고 여기서 멈춥니다")
                    } else if store.sceneReadingPaused, store.readsWhenIdle, store.tripWorkspace != nil {
                        Image(systemName: "pause.circle").help(Self.sceneReadingHelp)
                        Text("로컬 모델 사진 읽기 일시정지됨").lineLimit(1)
                        Button("다시 시작", action: store.resumeBackgroundSceneReading).buttonStyle(.link)
                            .help("아직 읽지 않은 사진부터 이어서 읽습니다")
                    } else if let notice = store.tripStandingNotice {
                        Text(notice).lineLimit(1).truncationMode(.middle)
                    } else {
                        // Keeps the line's height, so the window does not shift when a message comes and goes.
                        Text(verbatim: " ").accessibilityHidden(true)
                    }
                    Spacer(minLength: 0)
                    if store.importReport != nil { Button("가져오기 결과…") { store.showsReport = true }.buttonStyle(.link) }
                }
                .font(ArchiveFont.caption).foregroundStyle(ArchiveTheme.supportingText).padding(.horizontal, 16).padding(.vertical, 8)
            }.background(.background)
        }
    }
}
