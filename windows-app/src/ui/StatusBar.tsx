import type { JobProgress, ScenesStatus } from "../core/api";

/**
 * ArchiveStatusView: the window's one status line. While a job runs, its bar and 멈추기 stay on the line;
 * otherwise what was just done or the open trip's notice. 가져오기 결과… stays while a report is kept.
 */
export function StatusBar({ job, status, failure, onCancel, onShowReport, onShowFailure, scenes, onScenes }: {
  /** 쉴 때 사진 읽기: what it is reading, or that it is paused. */
  scenes?: ScenesStatus | null;
  onScenes?(action: "pause" | "resume"): void;
  job: JobProgress | null;
  status: string;
  failure?: { message: string; suggestion?: string } | null;
  onCancel?(): void;
  onShowReport?(): void;
  onShowFailure?(): void;
}) {
  const words = failure ? failure.message : status || job?.activity || "";
  const reading = !failure && !status && !job && scenes?.idleReading && scenes.sceneReading ? scenes : null;
  const readingHelp = "앱이 쉬는 동안 이 PC의 로컬 모델이 사진을 읽습니다 · 사진은 이 PC를 떠나지 않습니다";
  return (
    <footer className="statusbar">
      {job && (
        <progress className={`status-progress ${job.fraction === null ? "indeterminate" : ""}`} max={1}
          value={job.fraction ?? undefined} aria-label="진행" />
      )}
      {failure && <span className="status-warning" aria-hidden="true">⚠</span>}
      {reading?.activity && <span aria-hidden="true" title={readingHelp}>👁</span>}
      {reading && !reading.activity && reading.paused && <span aria-hidden="true" title={readingHelp}>⏸</span>}
      <span className="status-text" role={failure ? "alert" : "status"} aria-live={job && !failure && !status ? "off" : "polite"} title={reading ? readingHelp : job?.help ?? words}>{reading?.activity || (reading?.paused ? "로컬 모델 사진 읽기 일시정지됨" : words) || "\u00a0"}</span>
      {reading?.activity && onScenes && <button className="link" onClick={() => onScenes("pause")} title="읽은 결과는 그대로 두고 여기서 멈춥니다">일시정지</button>}
      {reading && !reading.activity && reading.paused && onScenes && <button className="link" onClick={() => onScenes("resume")} title="아직 읽지 않은 사진부터 이어서 읽습니다">다시 시작</button>}
      {failure && onShowFailure && <button className="link" onClick={onShowFailure} title={failure.suggestion || "무엇이 잘못됐는지 봅니다"}>자세히</button>}
      {job?.canCancel && onCancel && <button className="link" onClick={onCancel}>멈추기</button>}
      <span className="status-spacer" />
      {onShowReport && <button className="link" onClick={onShowReport}>가져오기 결과…</button>}
    </footer>
  );
}
