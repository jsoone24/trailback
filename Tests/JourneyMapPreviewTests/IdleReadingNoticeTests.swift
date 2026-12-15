import Testing
@testable import Journey

/// Turning 쉴 때 사진 읽기 on says on the one status line why the local model cannot read, and that 사진
/// 장면 읽기 in Settings was turned on with it, instead of changing either silently.
@MainActor
struct IdleReadingNoticeTests {
    @Test func nothingIsSaidWhenTheModelIsReadyAndSceneReadingWasAlreadyOn() {
        #expect(ArchiveStore.idleReadingNotice(turnedOnSceneReading: false, model: .ready) == nil)
    }

    @Test func turningSceneReadingOnWithItIsSaid() {
        #expect(ArchiveStore.idleReadingNotice(turnedOnSceneReading: true, model: .ready) == "설정의 '사진 장면 읽기'도 함께 켰습니다")
    }

    @Test func aModelThatIsNotRunningIsSaidFirstWithTheSceneReadingNoteAfterIt() {
        #expect(ArchiveStore.idleReadingNotice(turnedOnSceneReading: false, model: .notRunning)
            == "로컬 모델(Ollama)이 실행 중이 아니라 사진을 읽지 못합니다")
        #expect(ArchiveStore.idleReadingNotice(turnedOnSceneReading: true, model: .notRunning)
            == "로컬 모델(Ollama)이 실행 중이 아니라 사진을 읽지 못합니다 · 설정의 '사진 장면 읽기'도 함께 켰습니다")
    }

    @Test func aMissingImageModelIsSaid() throws {
        let notice = try #require(ArchiveStore.idleReadingNotice(turnedOnSceneReading: false, model: .missing))
        #expect(notice.contains("모델이 없어 사진을 읽지 못합니다"))
    }
}
