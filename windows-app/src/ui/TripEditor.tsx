import { DateField } from "./DateField";
import { isEnglish, locale } from "../i18n/index";
import { useCallback, useEffect, useRef, useState } from "react";
import { CoreError, type Core, type PeriodPhotosParams, type PeriodPhotosResult, type PeriodSelection, type TripDraft } from "../core/api";
import { Dialog } from "./Dialog";
import { PhotoTile } from "./PhotoTile";

type Action = Pick<PeriodPhotosParams, "toggle" | "clear" | "revert">;

/**
 * TripEditorView: name, period, location records and the period's photos, chosen one by one. The core
 * keeps the choice's rules (TripEditorPhotoSelection); this sheet carries its state between calls.
 */
export function TripEditor({ core, tripID, aroundPhotoID, onClose, onSaved }: {
  core: Core; tripID?: string; aroundPhotoID?: string; onClose(): void; onSaved(tripID: string): void;
}) {
  const [draft, setDraft] = useState<TripDraft | null>(null);
  const [title, setTitle] = useState("");
  const [start, setStart] = useState("");
  const [end, setEnd] = useState("");
  const [periodEntered, setPeriodEntered] = useState(false);
  const [unused, setUnused] = useState<Set<string>>(new Set());
  const [evidence, setEvidence] = useState<Set<string>>(new Set());
  const [showsEvidence, setShowsEvidence] = useState(false);
  const [selection, setSelection] = useState<PeriodPhotosResult | null>(null);
  const [counting, setCounting] = useState(false);
  const [saving, setSaving] = useState(false);
  const [error, setError] = useState<string | null>(null);
  // The selection state the next call sends back, and whether the dates moved since the last one.
  const state = useRef<PeriodSelection>({ included: [], excluded: [], followsPeriod: true });
  const datesChanged = useRef(true);
  const call = useRef(0);

  useEffect(() => {
    core.tripDraft(tripID ? { tripID } : aroundPhotoID ? { aroundPhotoID } : {}).then((d) => {
      setDraft(d); setTitle(d.title);
      setStart(d.startDate); setEnd(d.endDate);
      setPeriodEntered(d.periodKnown); setUnused(new Set(d.unusedModes ?? [])); setEvidence(new Set(d.sourceIDs));
    }).catch((e) => setError((e as Error).message));
  }, [core, tripID, aroundPhotoID]);

  const ask = useCallback((action: Action = {}) => {
    if (!draft || !periodEntered || !start || !end) return;
    const n = ++call.current;
    setCounting(true);
    core.periodPhotos({
      tripID: draft.existingTripID, saved: draft.existingTripID ? undefined : draft.photoIDs,
      zone: draft.zone, start, end, startZone: draft.startZone, endZone: draft.endZone,
      ...(draft.existingTripID ? {} : { draftStart: draft.start, draftEnd: draft.end }),
      ...state.current, datesChanged: datesChanged.current, ...action,
    }).then((r) => {
      if (n !== call.current) return;
      state.current = { included: r.included, excluded: r.excluded, followsPeriod: r.followsPeriod };
      datesChanged.current = false;
      setSelection(r); setCounting(false);
    }).catch((e) => { if (n === call.current) { setError((e as Error).message); setCounting(false); } });
  }, [core, draft, periodEntered, start, end]);

  // The dates changed (or were just entered): the core works out the period's photos again.
  useEffect(() => { datesChanged.current = true; ask(); }, [draft, periodEntered, start, end]); // eslint-disable-line react-hooks/exhaustive-deps

  const chosen = new Set(selection?.chosen ?? []);
  const chosenCount = selection?.chosenCount ?? 0;
  // Beside the disabled save button: what is still missing.
  const blocker = !title.trim() ? "이름 없음" : !periodEntered ? "기간 없음" : end < start ? "종료가 시작보다 빠름" : null;
  const valid = !blocker && !saving && !!selection;

  const save = async () => {
    if (!draft || !valid || !selection) return;
    setSaving(true); setError(null);
    try {
      const trip = await core.saveTrip({
        tripID: draft.existingTripID, title: title.trim(), start, end, zone: draft.zone, startZone: draft.startZone, endZone: draft.endZone,
        photoIDs: selection.chosen, sourceIDs: [...evidence], unusedModes: draft.unusedModes ? [...unused] : undefined,
        ...(draft.existingTripID ? {} : { draftStart: draft.start, draftEnd: draft.end }),
      });
      onSaved(trip.id);
    } catch (e) {
      setError(e instanceof CoreError || e instanceof Error ? e.message : String(e)); setSaving(false);
    }
  };
  const toggleIn = (set: Set<string>, value: string) => { const n = new Set(set); if (n.has(value)) n.delete(value); else n.add(value); return n; };

  return (
    <Dialog title={draft?.heading ?? (tripID ? "여행 편집" : "새 여행")} onCancel={onClose} width={620} large>
      {!draft ? (error ? <p className="supporting">{error}</p> : <div className="spinner" aria-hidden="true" />) : (
        <form className="trip-editor" onSubmit={(e) => { e.preventDefault(); void save(); }}>
          <label className="form-row"><span>이름</span><input value={title} onChange={(e) => setTitle(e.target.value)} autoFocus /></label>
          {periodEntered ? (
            <>
              <label className="form-row"><span>시작</span><DateField label="시작" value={start} onChange={setStart} /></label>
              <label className="form-row"><span>종료</span><DateField label="종료" value={end} onChange={setEnd} /></label>
              {draft.periodNote && <p className="caption supporting form-note">{draft.periodNote}</p>}
              <div className="form-row form-summary">
                <span />
                <span className="callout supporting tabular">{selection?.summary ?? (counting ? "사진 세는 중…" : "")}</span>
                {selection?.isChanged && <button type="button" onClick={() => ask({ revert: true })}>선택 되돌리기</button>}
              </div>
            </>
          ) : (
            <div className="form-row"><span>기간</span><button type="button" onClick={() => setPeriodEntered(true)}>날짜 입력</button></div>
          )}
          {draft.unusedModes && (
            <div className="form-row"><span>이 여행에서 타지 않은 이동 수단</span>
              <div className="form-checks">
                {draft.modeChoices.map((m) => (
                  <label key={m.mode}><input type="checkbox" checked={unused.has(m.mode)} onChange={() => setUnused((u) => toggleIn(u, m.mode))} /> {m.title}</label>
                ))}
              </div>
            </div>
          )}
          <div className="editor-scroll">
            <button type="button" className="disclosure" aria-expanded={showsEvidence} onClick={() => setShowsEvidence(!showsEvidence)}>
              <span className={`chevron ${showsEvidence ? "open" : ""}`} aria-hidden="true">›</span>{isEnglish ? `Location Track · ${evidence.size}` : `위치 기록 · ${evidence.size}개`}
            </button>
            {showsEvidence && (
              <div className="evidence-list">
                {(draft.evidenceSources ?? []).length === 0 && <span className="callout supporting">가져온 위치 기록 없음</span>}
                {(draft.evidenceSources ?? []).map((s) => (
                  <label key={s.id}><input type="checkbox" checked={evidence.has(s.id)} onChange={() => setEvidence((e) => toggleIn(e, s.id))} /> {isEnglish ? `${s.title} · ${s.pointCount}` : `${s.title} · ${s.pointCount}개`}</label>
                ))}
              </div>
            )}
            <div className="editor-divider" />
            <div className="editor-photos-head">
              <span className="headline tabular">사진 {chosenCount.toLocaleString(locale)}장</span>
              <button type="button" onClick={() => ask({ clear: true })} disabled={chosenCount === 0}>선택 해제</button>
            </div>
            <div className="editor-photos">
              {(selection?.photos ?? []).map((p) => (
                <PhotoTile key={p.photoID} photo={p} selected={chosen.has(p.photoID)} showsMark height={110} onSelect={() => ask({ toggle: p.photoID })} />
              ))}
            </div>
          </div>
          {error && <p className="callout error-text">{error}</p>}
          <div className="dialog-buttons">
            <span className="callout supporting dialog-status">{saving ? "저장 중…" : blocker ?? ""}</span>
            <button type="button" onClick={onClose}>취소</button>
            <button type="submit" className="prominent" disabled={!valid}>{draft.saveTitle}</button>
          </div>
        </form>
      )}
    </Dialog>
  );
}
