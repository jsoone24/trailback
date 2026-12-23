import { useEffect, useRef, useState } from "react";
import { CoreError } from "../core/rpc";
import type { Core, SemanticMatch } from "../core/api";
import { Confirm, Dialog } from "./Dialog";

/** 의미로 찾기: the typed words searched against the photos' scene descriptions (Ollama), after the policy is chosen. */
export function SemanticSearch({ core, query, onResult }: { core: Core; query: string; onResult(matches: SemanticMatch[] | null): void }) {
  const [phase, setPhase] = useState<"idle" | "running" | "policy" | "ask">("idle");
  const [ask, setAsk] = useState<{ requests: number; descriptions: number; bytes: number } | null>(null);
  const [message, setMessage] = useState("");
  const job = useRef<string | null>(null);
  // The policy now in force and how many reviewed descriptions the search can read (photos.semanticPolicy).
  const [policy, setPolicy] = useState<{ policy: "off" | "local" | "ask"; model?: string; descriptions?: number } | null>(null);
  const loadPolicy = () => { if (core.supports("photos.semanticPolicy")) void core.semanticPolicy().then(setPolicy).catch(() => {}); };
  useEffect(loadPolicy, [core]);
  const policyWords = policy ? { off: "꺼짐", local: "이 PC에서 사용", ask: "검색할 때마다 묻기" }[policy.policy] : "";
  useEffect(() => core.onJobDone((d) => {
    if (d.jobID !== job.current) return;
    job.current = null; setPhase("idle");
    if (d.semantic) { onResult(d.semantic.matches); setMessage(`${d.semantic.matches.length}장을 찾았습니다${d.semantic.complete === false ? " · 일부 사진은 아직 읽지 못했습니다" : ""}`); }
    else setMessage(d.status ?? (d.outcome === "cancelled" ? "의미 검색을 중단했습니다" : "의미 검색에 실패했습니다"));
  }), [core, onResult]);
  const start = (confirmed?: boolean) => {
    setPhase("running"); setMessage("");
    core.semanticSearch(query, undefined, confirmed).then((r) => {
      if ("asks" in r) { setAsk(r.asks); setPhase("ask"); }
      else if ("jobID" in r) job.current = r.jobID;
      else { setPhase("idle"); onResult(r.result.matches); setMessage(`${r.result.matches.length}장을 찾았습니다`); }
    }).catch((e) => {
      setPhase("idle");
      if (e instanceof CoreError && e.kind === "policyOff") setPhase("policy");
      else if (e instanceof CoreError && e.kind === "noDescriptions") setMessage("검토한 사진 설명이 없습니다. 설정에서 사진 장면 읽기를 켜고 경로를 찾은 뒤 다시 시도하세요.");
      else setMessage((e as Error).message);
    });
  };
  const choose = (policy: "local" | "ask") => core.setSemanticPolicy(policy).then(() => { loadPolicy(); if (query) start(); else setPhase("idle"); }).catch((e) => { setPhase("idle"); setMessage((e as Error).message); });
  return (
    <>
      <button disabled={!query || phase === "running"} onClick={() => start()} title="사진 설명(이 PC의 Ollama가 읽은 장면)에서 뜻이 비슷한 사진을 찾습니다">
        {phase === "running" ? "찾는 중…" : "의미로 찾기"}
      </button>
      {policy && <button type="button" className="link-button caption" onClick={() => setPhase("policy")} title={`사용 방식: ${policyWords}${policy.descriptions !== undefined ? ` · 검토한 설명 ${policy.descriptions}개` : ""}`}>사용 방식…</button>}
      {message && <span className="caption supporting" role="status">{message}</span>}
      {phase === "policy" && (
        <Dialog title="의미 검색 사용 방식" onCancel={() => setPhase("idle")}>
          <p className="callout">사진 설명을 이 PC의 Ollama 모델로 찾습니다. 사진과 글자는 이 PC를 떠나지 않습니다. 사용 방식을 먼저 고르세요.</p>
          <div className="dialog-buttons">
            <button onClick={() => setPhase("idle")}>취소</button>
            <button onClick={() => void choose("ask")}>검색할 때마다 묻기</button>
            <button className="prominent" onClick={() => void choose("local")}>이 PC에서 사용</button>
          </div>
        </Dialog>
      )}
      {phase === "ask" && ask && (
        <Confirm title="의미 검색을 시작할까요?" message={`사진 설명 ${ask.descriptions}개를 모델에 ${ask.requests}번 물어봅니다. 이 PC의 Ollama에서만 처리합니다.`}
          action="시작" onCancel={() => setPhase("idle")} onConfirm={() => start(true)} />
      )}
    </>
  );
}
