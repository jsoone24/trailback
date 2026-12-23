import { useEffect, useMemo, useRef, useState } from "react";
import { Dialog } from "./Dialog";
import type { Core, DayPhoto, RoadChoice, RoadDataset, RoadLeg, RoadLegsResult } from "../core/api";

const MODES: { id: string; title: string }[] = [{ id: "walking", title: "걷기" }, { id: "cycling", title: "자전거" }, { id: "driving", title: "차량" }];

/** The day map's 도로 후보 (RecallTripMapView's road file row): which saved road file and mode to compare with the
 *  recorded positions, the stretches it found, and 촬영 위치와 비교 for each. */
export function useRoadCandidates(core: Core, tripID: string, dayID: string | undefined, revision: number, onStatus: (s: string) => void, enabled = true) {
  const supported = enabled && core.supports("roadFile.legs");
  const [datasets, setDatasets] = useState<RoadDataset[]>([]);
  const [preparing, setPreparing] = useState(false);
  const [prepared, setPrepared] = useState("");
  const [choices, setChoices] = useState<RoadChoice[]>([]);
  const [result, setResult] = useState<RoadLegsResult | null>(null);
  const [hidden, setHidden] = useState(false);
  const [fit, setFit] = useState<{ key: number; box: [number, number, number, number] } | null>(null);
  const [detail, setDetail] = useState<RoadLeg | null>(null);
  useEffect(() => {
    if (!supported) return;
    let live = true;
    Promise.all([core.roadDatasets(), core.roadChoices(tripID)]).then(([d, c]) => { if (live) { setDatasets(d); setChoices(c); } }).catch(() => {});
    return () => { live = false; };
  }, [core, supported, tripID]);
  useEffect(() => {
    if (!supported || !dayID || choices.length === 0) { setResult(null); return; }
    let live = true;
    core.roadLegs(tripID, dayID).then((r) => { if (live) { setResult(r); setHidden(false); if (r.notice) onStatus(r.notice); } })
      .catch((e) => { if (live) { setResult(null); onStatus(e.message); } });
    return () => { live = false; };
  }, [core, supported, tripID, dayID, choices, revision, onStatus]);
  const save = (next: RoadChoice[]) => {
    setChoices(next);
    core.setRoadChoices(tripID, next).catch((e) => onStatus(e.message));
  };
  const legs = hidden ? [] : result?.legs ?? [];
  const boxOf = (ls: RoadLeg[]): [number, number, number, number] | null => {
    const pts = ls.flatMap((l) => l.geometry);
    if (pts.length === 0) return null;
    return [Math.min(...pts.map((p) => p[0])), Math.min(...pts.map((p) => p[1])), Math.max(...pts.map((p) => p[0])), Math.max(...pts.map((p) => p[1]))];
  };
  const fitTo = (ls: RoadLeg[]) => { const box = boxOf(ls); if (box) setFit((f) => ({ key: (f?.key ?? 0) + 1, box })); };
  const prepare = () => {
    setPreparing(true); setPrepared("");
    core.prepareNetworkExtent().then((r) => setPrepared(r.prepared + r.failed === 0 ? "준비가 필요한 도로망이 없습니다." : `도로망 범위 준비 완료 ${r.prepared}개${r.failed ? ` · 실패 ${r.failed}개` : ""}`))
      .catch((e) => setPrepared((e as Error).message)).finally(() => setPreparing(false));
  };
  const canPrepare = core.supports("network.prepareExtent");
  return { prepare, preparing, prepared, canPrepare, supported, datasets, choices, save, result, legs, hidden, setHidden, fit, fitTo, detail, setDetail,
    lines: useMemo(() => legs.map((l) => l.geometry), [legs]) };
}

export type RoadState = ReturnType<typeof useRoadCandidates>;

export function RoadCandidatesBar({ state }: { state: RoadState }) {
  const [open, setOpen] = useState(false);
  const ref = useRef<HTMLDivElement>(null);
  useEffect(() => {
    if (!open) return;
    const close = (e: MouseEvent) => { if (!ref.current?.contains(e.target as Node)) setOpen(false); };
    window.addEventListener("mousedown", close);
    return () => window.removeEventListener("mousedown", close);
  }, [open]);
  if (!state.supported || state.datasets.length === 0) return null;
  const { legs, result } = state;
  const has = (d: RoadDataset, mode: string) => state.choices.some((c) => c.dataset === d.id && c.digest === d.digest && c.mode === mode);
  const toggle = (d: RoadDataset, mode: string) => state.save(has(d, mode)
    ? state.choices.filter((c) => !(c.dataset === d.id && c.digest === d.digest && c.mode === mode))
    : [...state.choices, { dataset: d.id, digest: d.digest, mode }]);
  const partial = legs.some((l) => l.partial) ? " · 부분 경로 포함" : "";
  const count = legs.length > 1 ? ` · ${legs.length}구간` : "";
  return (
    <div className="road-bar caption" ref={ref}>
      {legs.length > 0
        ? <span title={`${result?.source ?? ""} · 도로망 예상 경로, 실제 이동 미확인`}>{result?.modeLabel} 도로 후보{count}{partial}</span>
        : <span className="supporting">{state.choices.length > 0 ? (state.hidden ? "도로 후보 숨김" : "이날 도로 후보 없음") : "도로 후보"}</span>}
      <span className="spacer" />
      <div className="road-menu-wrap">
        <button type="button" onClick={() => setOpen((o) => !o)}>도로 자료 ▾</button>
        {open && (
          <div className="road-menu" role="menu">
            {state.datasets.map((d) => (
              <div key={d.id} className="road-dataset">
                <div title={`${d.attribution} · 길 ${d.wayCount}개`}><strong>{d.title}</strong></div>
                {d.warnings.map((w, i) => <div key={i} className="supporting">{w}</div>)}
                {MODES.map((m) => (
                  <label key={m.id}><input type="checkbox" checked={has(d, m.id)} onChange={() => toggle(d, m.id)} /> {m.title}</label>
                ))}
              </div>
            ))}
            {state.canPrepare && state.datasets.length > 0 && (
              <div className="road-dataset">
                <button type="button" disabled={state.preparing} onClick={state.prepare}>{state.preparing ? "준비 중…" : "도로망 범위 준비"}</button>
                {state.prepared && <div className="supporting" role="status">{state.prepared}</div>}
              </div>
            )}
          </div>
        )}
      </div>
      {legs.length > 0 && (
        <>
          <select aria-label="구간 보기" value="" onChange={(e) => { const l = legs.find((x) => x.id === e.target.value); if (l) state.fitTo([l]); }}>
            <option value="">구간 보기</option>
            {legs.map((l) => <option key={l.id} value={l.id}>{`${MODES.find((m) => m.id === l.mode)?.title ?? l.mode} ${l.meters >= 1000 ? (l.meters / 1000).toFixed(1) + "km" : Math.round(l.meters) + "m"}`}</option>)}
          </select>
          <button type="button" onClick={() => state.fitTo(legs)}>도로 후보에 맞추기</button>
          <button type="button" onClick={() => legs.length === 1 ? state.setDetail(legs[0]) : state.setDetail(legs[0])}>촬영 위치와 비교…</button>
        </>
      )}
      {state.choices.length > 0 && <button type="button" aria-label="도로 후보 숨기기" title="도로 후보 숨기기" onClick={() => state.setHidden(!state.hidden)}>{state.hidden ? "보이기" : "✕"}</button>}
    </div>
  );
}

/** RoadFileEvidenceView: the stretch, the recorded positions it was computed from, and the photos among them. */
export function RoadEvidenceSheet({ leg, source, photos, onClose, onOpenPhoto }: {
  leg: RoadLeg; source: string; photos: DayPhoto[]; onClose(): void; onOpenPhoto(p: DayPhoto): void;
}) {
  const byID = new Map(photos.map((p) => [p.photoID, p]));
  const distance = (m: number) => (m >= 1000 ? `${(m / 1000).toFixed(1)}km` : `${Math.round(m)}m`);
  const mode = MODES.find((m) => m.id === leg.mode)?.title ?? leg.mode;
  return (
    <Dialog title={`${mode} 후보 · ${distance(leg.meters)}`} onCancel={onClose} width={540}>
      <div className="road-evidence">
        <div className="supporting">{leg.partial ? "일부 구간" : "전체 구간"}</div>
        <h4>계산에 사용한 위치 기록 {leg.anchors.length}개</h4>
        <div className="road-anchors">
          {leg.anchors.map((a) => {
            const photo = a.photoID ? byID.get(a.photoID) : undefined;
            return (
              <div key={a.id} className="road-anchor">
                <span className="tabular">{a.localTime}</span>
                <span className="supporting">길까지 {distance(a.meters)}</span>
                <span className="spacer" />
                {photo && <button type="button" className="link" onClick={() => onOpenPhoto(photo)}>{photo.filename}</button>}
              </div>
            );
          })}
        </div>
        <p className="caption supporting">도로 자료: {source}</p>
        <p className="caption supporting">점은 위치 기록, 선은 도로망으로 계산한 후보입니다. 실제 이동 수단은 확인되지 않았습니다.</p>
        <div className="sheet-actions"><button type="button" onClick={onClose}>닫기</button></div>
      </div>
    </Dialog>
  );
}
