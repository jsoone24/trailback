import { useEffect, useState } from "react";
import type { AIJob, AIState, Core } from "../core/api";
import { Confirm } from "./Dialog";

/** 사진 설명 (AI): the scene a local model read from the photo, and the owner's 확정 / 수정 / 버림 of it. */
export function PhotoAI({ core, photoID, tripID }: { core: Core; photoID: string; tripID?: string }) {
  const [open, setOpen] = useState(false);
  const [state, setState] = useState<AIState | null>(null);
  const [message, setMessage] = useState("");
  const [busy, setBusy] = useState<string | null>(null);
  const [asks, setAsks] = useState<{ stage: string; bytes: number; again(): void } | null>(null);
  const [blocked, setBlocked] = useState<{ jobID: string; text: string } | null>(null);
  const [editing, setEditing] = useState<{ resultID: string; text: string } | null>(null);
  const load = () => core.aiState(photoID, tripID).then(setState).catch((e) => setMessage((e as Error).message));
  useEffect(() => { setState(null); setMessage(""); setEditing(null); if (open) void load(); }, [photoID, tripID, open]);
  useEffect(() => core.onJobDone((d) => {
    if (d.jobID !== busy && d.aiJob !== busy) return;
    if (d.aiBlocked) { setBlocked({ jobID: d.aiJob ?? d.jobID, text: d.aiBlocked }); return; }
    setBusy(null); setMessage(d.outcome === "failed" ? d.status ?? "읽지 못했습니다" : ""); void load();
  }), [core, busy, photoID, tripID]);
  const start = (p: { forceNew?: boolean; confirmed?: boolean } = {}) => {
    setMessage(""); setAsks(null);
    core.aiReadPhoto({ photoID, ...(tripID ? { tripID } : {}), includeText: true, ...p }).then((r) => {
      if (r.asks) setAsks({ ...r.asks, again: () => start({ ...p, confirmed: true }) });
      else if (r.jobID) setBusy(r.jobID);
      else void load();
    }).catch((e) => setMessage((e as Error).message));
  };
  const review = (job: AIJob, decision: "keep" | "edit" | "dismiss", text: string) => {
    const id = job.result?.resultID; if (!id) return;
    core.aiReview(id, decision, text).then(() => { setEditing(null); void load(); }).catch((e) => setMessage((e as Error).message));
  };
  const setPolicy = async (policy: "local" | "ask") => {
    try {
      const models = await core.aiModels();
      const model = state?.vision.model ?? models[0]?.name;
      if (!model) { setMessage("Ollama에 설치된 모델이 없습니다. 모델을 설치한 뒤 다시 시도하세요."); return; }
      await core.aiSetPolicy("vision", policy, model); void load();
    } catch (e) { setMessage(ollamaWords(e as Error)); }
  };
  const scene = state?.jobs.find((j) => j.stage === "scene" && j.state === "completed" && j.result?.scene);
  return (
    <div className="inspector-ai">
      <button className="disclosure" aria-expanded={open} onClick={() => setOpen(!open)}>
        <span className={`chevron ${open ? "open" : ""}`} aria-hidden="true">›</span>사진 설명 (AI)
      </button>
      {open && (
        <div className="inspector-details">
          {state?.reviewedText && <div className="inspector-info"><div className="caption supporting">직접 확인한 설명</div><div className="callout selectable">{state.reviewedText}</div></div>}
          {state?.vision.policy === "off" && (
            <div className="inspector-info">
              <div className="caption supporting">사진 읽기가 꺼져 있습니다. 사진과 글자는 이 PC의 Ollama 모델로만 처리합니다. 사용 방식을 고르세요.</div>
              <div className="inspector-actions">
                <button onClick={() => void setPolicy("local")}>이 PC에서 읽기</button>
                <button onClick={() => void setPolicy("ask")}>읽을 때마다 묻기</button>
              </div>
            </div>
          )}
          {scene?.result?.scene && (
            <div className="inspector-info selectable">
              <div className="caption supporting">{scene.stageTitle}{scene.model ? ` · ${scene.model}` : ""}</div>
              <div className="callout">{scene.result.scene.text}</div>
              {scene.result.scene.visibleText.length > 0 && <div className="caption">보이는 글자: {scene.result.scene.visibleText.join(" · ")}</div>}
              {scene.result.scene.clues.length > 0 && <div className="caption">단서: {scene.result.scene.clues.join(" · ")}</div>}
              {scene.result.scene.uncertainties.length > 0 && <div className="caption supporting">확실하지 않은 점: {scene.result.scene.uncertainties.join(" · ")}</div>}
              {scene.result.validationIssue && <div className="caption error-text">{scene.result.validationIssue}</div>}
              {scene.result.review && <div className="caption supporting">검토: {{ keep: "확정", edit: "수정", dismiss: "버림" }[scene.result.review.decision]}</div>}
              {editing?.resultID === scene.result.resultID
                ? <>
                    <textarea value={editing.text} rows={4} aria-label="설명 수정" onChange={(e) => setEditing({ ...editing, text: e.target.value })} />
                    <div className="inspector-actions"><button onClick={() => setEditing(null)}>취소</button><button className="prominent" disabled={!editing.text.trim()} onClick={() => review(scene, "edit", editing.text.trim())}>수정해 저장</button></div>
                  </>
                : <div className="inspector-actions">
                    <button onClick={() => review(scene, "keep", scene.suggestedText ?? scene.result!.scene!.text)}>확정</button>
                    <button onClick={() => setEditing({ resultID: scene.result!.resultID, text: scene.suggestedText ?? scene.result!.scene!.text })}>수정…</button>
                    <button onClick={() => review(scene, "dismiss", "")}>버림</button>
                  </div>}
            </div>
          )}
          {state?.jobs.filter((j) => j.state === "failed" || j.blockReason).map((j) => <div key={j.jobID} className="caption error-text">{j.stageTitle}: {j.blockReason ?? "읽지 못했습니다"}</div>)}
          {busy && <div className="caption supporting">읽는 중…{" "}<button className="link-button" onClick={() => { void core.aiCancelQueued(busy); setBusy(null); }}>중단</button></div>}
          {message && <div className="caption error-text" role="alert">{message}</div>}
          <div className="inspector-actions">
            <button disabled={!!busy} onClick={() => start()}>{scene ? "다시 읽기" : "사진 읽기"}</button>
            {scene && <button disabled={!!busy} onClick={() => start({ forceNew: true })}>새로 읽기</button>}
          </div>
        </div>
      )}
      {asks && <Confirm title="사진을 읽을까요?" message={`${asks.stage} 단계에서 약 ${Math.round(asks.bytes / 1024)} KB를 이 PC의 Ollama 모델에 보냅니다.`} action="읽기" onCancel={() => setAsks(null)} onConfirm={asks.again} />}
      {blocked && <Confirm title="메모리가 부족합니다" message={`${blocked.text} 그래도 계속하면 다른 작업이 느려질 수 있습니다.`} action="그래도 계속" onCancel={() => { setBlocked(null); setBusy(null); }}
        onConfirm={() => { const b = blocked; setBlocked(null); core.aiRun(b.jobID, true).catch((e) => setMessage((e as Error).message)); }} />}
    </div>
  );
}

/** A refused connection to Ollama says so in words; the core's own message is kept for anything else. */
function ollamaWords(e: Error): string {
  return /NSURLError|ECONNREFUSED|-1004/.test(e.message) ? "Ollama에 연결하지 못했습니다. Ollama를 실행한 뒤 다시 시도하세요." : e.message;
}
