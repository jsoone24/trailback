import { useEffect, useState } from "react";
import { PhotoAI } from "./PhotoAI";
import type { Core, PhotoInfo, PhotoSubjects, TimeZoneCandidate } from "../core/api";
import { platform } from "../platform";
import { Dialog } from "./Dialog";
import { sendCommand } from "./commands";

/** The file manager's name where the Mac says Finder. */
const fileManager = navigator.userAgent.includes("Windows") ? "탐색기" : "파일 관리자";

/**
 * PhotoInspectorView (사진 정보, Ctrl+I): the selected photo's time, place and camera first; its
 * file, related files and earlier fixes under 자세한 정보. The core writes every line.
 */
export function PhotoInspector({ core, photoID, tripID, onSelectPhoto }: {
  core: Core; photoID: string | null; tripID?: string; onSelectPhoto(id: string): void;

}) {
  const [info, setInfo] = useState<PhotoInfo | null>(null);
  const [error, setError] = useState<string | null>(null);
  const [revealFailure, setRevealFailure] = useState<string | null>(null);
  // 사진 속 장소: recorded as what the photo shows; the shot place and route stay as they are.
  const [subjects, setSubjects] = useState<PhotoSubjects | null>(null);
  const [editingSubjects, setEditingSubjects] = useState(false);
  useEffect(() => {
    setSubjects(null); setEditingSubjects(false);
    if (!photoID || !core.supports("photo.subjects")) return;
    let live = true;
    core.photoSubjects(photoID).then((s) => { if (live) setSubjects(s); }).catch((e) => { if (live) setError((e as Error).message); });
    return () => { live = false; };
  }, [core, photoID]);
  const [showsDetails, setShowsDetails] = useFlag("inspector.details.expanded");
  useEffect(() => {
    setInfo(null); setError(null); setRevealFailure(null);
    if (!photoID) return;
    let live = true;
    core.photoInfo(photoID, tripID).then((i) => { if (live) setInfo(i); }).catch((e) => { if (live) setError((e as Error).message); });
    return () => { live = false; };
  }, [core, photoID]);

  if (!photoID) {
    return (
      <aside className="inspector inspector-empty">
        <svg width="28" height="28" viewBox="0 0 24 24" aria-hidden="true"><path d="M12 3a9 9 0 1 0 .1 0 M12 11v6 M12 7.5h.01" fill="none" stroke="currentColor" strokeWidth="1.6" strokeLinecap="round" /></svg>
        <h2>사진을 선택하세요</h2>
        <p className="callout supporting">찍은 시각과 장소, 카메라를 볼 수 있습니다.</p>
      </aside>
    );
  }
  const decide = (decision: "confirm" | "reject" | "reopen") => {
    if (!tripID) return;
    core.decideEstimate(tripID, photoID, decision)
      .then((r) => { window.dispatchEvent(new CustomEvent("trailback:edited", { detail: r })); return core.photoInfo(photoID, tripID).then(setInfo); })
      .catch((e) => setError((e as Error).message));
  };
  // 이 시간으로 / 이 위치로 되돌리기: an earlier fix written back; Ctrl+Z takes it back again.
  const restore = (h: PhotoInfo["history"][number]) => {
    (h.kind === "clock" ? core.restoreClock(h.revisionID) : core.restoreLocation(h.revisionID))
      .then((r) => { window.dispatchEvent(new CustomEvent("trailback:edited", { detail: r })); return core.photoInfo(photoID, tripID).then(setInfo); })
      .catch((e) => setError((e as Error).message));
  };
  if (!info) return <aside className="inspector inspector-empty">{error ? <p className="callout supporting">{error}</p> : <div className="spinner" aria-hidden="true" />}</aside>;
  return (
    <aside className="inspector" aria-label="사진 정보">
      {info.thumbPath && <img className="inspector-image" src={platform.fileUrl(info.thumbPath)} alt={info.filename} />}
      <div className="inspector-summary selectable">
        <div className="headline">{info.filename}</div>
        <div className="callout tabular">{info.captureLine}</div>
        {info.place && <div className="callout">{info.place}</div>}
        {subjects?.line && <div className="callout">{subjects.line}</div>}
        {info.placeBasis && <div className="caption supporting">{info.placeBasis}</div>}
        <div className="caption supporting">{info.cameraLine}</div>
      </div>
      {info.received && (
        <div className="inspector-notice">
          <div className="callout">받은 사진</div>
          <div className="caption supporting">{info.received.explanation}</div>
          {tripID && core.supports("photo.decideEstimate") && (
            <div className="inspector-actions">
              {info.received.decision
                ? <button onClick={() => decide("reopen")}>다시 정하기</button>
                : <><button onClick={() => decide("confirm")}>이 위치가 맞아요</button><button onClick={() => decide("reject")}>아니에요</button></>}
            </div>
          )}
        </div>
      )}
      {info.notices.map((n) => (
        <div key={n.title} className="inspector-notice">
          <div className="callout">⚠ {n.title}</div>
          {n.detail && <div className="caption supporting">{n.detail}</div>}
        </div>
      ))}
      <div className="inspector-actions">
        {tripID && core.supports("photo.setPlaces") && (
          <button onClick={() => sendCommand("photo:place")} title="열린 여행의 하루 지도에서 이 사진의 핀을 끌어 옮깁니다">지도에서 위치 옮기기</button>
        )}
        {subjects && <button onClick={() => setEditingSubjects(true)}>사진 속 장소 편집…</button>}
        <button disabled={info.originalMissing} onClick={() => { setRevealFailure(null); platform.reveal(info.path).catch(() => setRevealFailure(`원본 파일을 찾을 수 없어 ${fileManager}에서 보여 주지 못했습니다. 파일이 옮겨졌거나 디스크가 연결되지 않았을 수 있습니다.`)); }}
          title={info.originalMissing ? `원본이 이 위치에 없어 ${fileManager}에서 보여 줄 수 없습니다. 사진 폴더를 다시 연결하세요.` : `원본 파일을 ${fileManager}에서 보여 줍니다.`}>
          {fileManager}에서 보기
        </button>
        {revealFailure && <div className="caption error-text" role="alert">{revealFailure}</div>}
      </div>
      <button className="disclosure" aria-expanded={showsDetails} onClick={() => setShowsDetails(!showsDetails)}>
        <span className={`chevron ${showsDetails ? "open" : ""}`} aria-hidden="true">›</span>자세한 정보
      </button>
      {showsDetails && (
        <div className="inspector-details">
        {core.supports("photo.clockZones") && core.supports("photo.setClockZone") && <ClockZonePicker core={core} photoID={photoID} tripID={tripID} />}
        {core.supports("photo.timeZoneCandidates") && core.supports("photo.setClockZone") && (
          <TimeZoneCandidates core={core} photoID={photoID} tripID={tripID} />
        )}

          {info.details.map((d, i) => d.label ? (
            <div key={i} className="inspector-info">
              <div className="headline">{d.label}</div>
              <div className="callout selectable">{d.value}</div>
              {d.detail && <div className="caption supporting">{d.detail}</div>}
            </div>
          ) : (
            // A line under the row above (the time basis).
            <div key={i} className="caption supporting inspector-under">{d.value}</div>
          ))}
          {info.related.filter((r) => r.photos.length > 0).map((r) => (
            <div key={r.title} className="inspector-info">
              <div className="headline">{r.title}</div>
              <div className="caption supporting">{r.detail}</div>
              {r.photos.map((p) => <button key={p.photoID} className="link left" onClick={() => onSelectPhoto(p.photoID)}>{p.relativePath}</button>)}
              {!!r.more && <div className="caption">같은 내용의 사진 {r.more}장 더 있음</div>}
            </div>
          ))}
          {core.supports("ai.state") && <PhotoAI core={core} photoID={photoID} tripID={tripID} />}
          {info.previewIssue && <div className="caption supporting">{info.previewIssue}</div>}
          {info.history.length > 0 && (
            <div className="inspector-info">
              <div className="headline">이전 고친 기록</div>
              {info.history.map((h) => (
                <div key={h.revisionID} className="inspector-history">
                  <div className="caption">{h.text}</div>
                  {(h.when || h.detail) && <div className="caption supporting">{[h.when, h.detail].filter(Boolean).join(" · ")}</div>}
                  {h.restore && (h.kind === "clock" ? core.supports("photo.restoreClock") : core.supports("photo.restoreLocation")) && <button onClick={() => restore(h)}>{h.restore}</button>}
                </div>
              ))}
            </div>
          )}
        </div>
      )}
      {editingSubjects && subjects && (
        <SubjectsDialog core={core} photoID={photoID} initial={subjects} onChange={setSubjects} onClose={() => setEditingSubjects(false)} />
      )}
    </aside>
  );
}

function useFlag(key: string): [boolean, (v: boolean) => void] {
  const [on, set] = useState(() => localStorage.getItem(key) === "true");
  return [on, (v) => { localStorage.setItem(key, String(v)); set(v); }];
}

/** The small dialog 사진 속 장소 edits in: saved rows with 기록 해제, a name field, 닫기 / 저장. */
function SubjectsDialog({ core, photoID, initial, onChange, onClose }: {
  core: Core; photoID: string; initial: PhotoSubjects; onChange(s: PhotoSubjects): void; onClose(): void;
}) {
  const [state, setState] = useState(initial);
  const [name, setName] = useState("");
  const [error, setError] = useState<string | null>(null);
  const [reasons, setReasons] = useState<Record<string, string>>({});
  const apply = (s: PhotoSubjects) => { setState(s); onChange(s); setError(null); };
  const save = async () => {
    try { apply(await core.recordPhotoSubject(photoID, name)); setName(""); } catch (e) { setError((e as Error).message); }
  };
  const remove = async (id: string) => {
    try { apply(await core.removePhotoSubject(photoID, id)); } catch (e) { setError((e as Error).message); }
  };
  const reason = async (id: string) => {
    if (reasons[id]) { setReasons(({ [id]: _, ...rest }) => rest); return; }
    try { const r = await core.photoSubjectReview(photoID, id); setReasons((m) => ({ ...m, [id]: r.detail })); } catch (e) { setError((e as Error).message); }
  };
  return (
    <Dialog title="사진 속 장소" onCancel={onClose} width={420}>
      <p className="supporting dialog-message">사진에 보이는 건물이나 장소를 기록합니다. 촬영 위치와 이동 경로는 그대로 유지됩니다.</p>
      {state.subjects.map((s) => (
        <div key={s.id} className="subject-row">
          <div className="subject-main">
            <div className="callout">{s.name}</div>
            {s.placeLine && <div className="caption supporting">{s.placeLine}</div>}
            {s.review && <button className="link left caption" onClick={() => void reason(s.id)}>피사체로 기록한 근거 · {s.review.model}</button>}
            {reasons[s.id] && <div className="caption supporting selectable">{reasons[s.id]}</div>}
          </div>
          <button onClick={() => void remove(s.id)}>기록 해제</button>
        </div>
      ))}
      <input type="text" placeholder="사진에 보이는 장소 이름" aria-label="사진에 보이는 장소 이름" value={name}
        onChange={(e) => setName(e.target.value)} onKeyDown={(e) => { if (e.key === "Enter") { e.preventDefault(); void save(); } }} />
      {error && <div className="caption error-text" role="alert">{error}</div>}
      <div className="dialog-buttons">
        <button onClick={onClose}>닫기</button>
        <button className="prominent" disabled={!name.trim()} onClick={() => void save()}>저장</button>
      </div>
    </Dialog>
  );
}

/** 카메라 시계의 시간대: which zone the camera's clock was set to; the choice goes through photo.setClockZone. */
function ClockZonePicker({ core, photoID, tripID }: { core: Core; photoID: string; tripID?: string }) {
  const [zones, setZones] = useState<Awaited<ReturnType<Core["clockZones"]>> | null>(null);
  const [error, setError] = useState("");
  const [again, setAgain] = useState(0);
  useEffect(() => {
    let live = true; setZones(null); setError("");
    core.clockZones(photoID, tripID).then((z) => { if (live) setZones(z); }).catch((e) => { if (live) setError((e as Error).message); });
    return () => { live = false; };
  }, [core, photoID, tripID, again]);
  // A zone chosen from the 후보 list changes this too: read again after any edit made here.
  useEffect(() => {
    const edited = () => setAgain((n) => n + 1);
    window.addEventListener("trailback:edited", edited);
    return () => window.removeEventListener("trailback:edited", edited);
  }, []);
  if (!zones?.available) return error ? <div className="caption error-text" role="alert">{error}</div> : null;
  const choose = (value: string) => {
    core.setClockZone({ photoID, timeZoneID: value || null, ...(tripID ? { tripID } : {}) })
      .then((r) => { setError(""); window.dispatchEvent(new CustomEvent("trailback:edited", { detail: r })); core.clockZones(photoID, tripID).then(setZones).catch((e) => setError((e as Error).message)); })
      .catch((e) => setError((e as Error).message));
  };
  return (
    <div className="inspector-zones">
      <label className="caption">카메라 시계의 시간대{" "}
        <select value={zones.current ?? ""} onChange={(e) => choose(e.target.value)}>
          <option value="">{zones.embeddedLabel ?? "촬영 기록 그대로"}</option>
          {zones.likely.length > 0 && <optgroup label="가능성이 높은 시간대">{zones.likely.map((z) => <option key={z.id} value={z.id}>{z.name}</option>)}</optgroup>}
          <optgroup label="다른 시간대">{zones.others.map((z) => <option key={z.id} value={z.id}>{z.name}</option>)}</optgroup>
        </select>
      </label>
      {error && <div className="caption error-text" role="alert">{error}</div>}
    </div>
  );
}

/** RecordingTimeZoneSuggestionsView: 촬영 시간대 후보, compared on demand; nothing changes before 이 후보로 미리보기. */
function TimeZoneCandidates({ core, photoID, tripID }: { core: Core; photoID: string; tripID?: string }) {
  const [open, setOpen] = useState(false);
  const [busy, setBusy] = useState(false);
  const [candidates, setCandidates] = useState<TimeZoneCandidate[]>([]);
  const [notice, setNotice] = useState("");
  useEffect(() => { setCandidates([]); setNotice(""); setBusy(false); }, [photoID]);
  const compare = () => {
    setBusy(true); setNotice(""); setCandidates([]);
    core.timeZoneCandidates(photoID, tripID).then((r) => {
      setCandidates(r.candidates);
      setNotice(r.notice ?? (r.candidates.length === 0 ? "촬영 시각이나 비교할 근거가 부족합니다. 원래 시계 설정이나 확인한 시각을 직접 입력하세요." : ""));
    }).catch((e) => setNotice((e as Error).message)).finally(() => setBusy(false));
  };
  const use = (c: TimeZoneCandidate) => {
    core.setClockZone({ photoID, timeZoneID: c.parameters.timeZoneID, repeatedTime: c.parameters.repeatedTime, ...(tripID ? { tripID } : {}) })
      .then((r) => { window.dispatchEvent(new CustomEvent("trailback:edited", { detail: r })); setCandidates([]); })
      .catch((e) => setNotice((e as Error).message));
  };
  return (
    <div className="inspector-zones">
      <button className="disclosure" aria-expanded={open} onClick={() => setOpen(!open)}>
        <span className={`chevron ${open ? "open" : ""}`} aria-hidden="true">›</span>촬영 시간대 후보
      </button>
      {open && (
        <div className="inspector-details">
          <div className="caption supporting">카메라가 출발지(집)의 시간을 그대로 유지했을 수도 있습니다. 현지 시간대와 촬영 기록의 시간대를 따로 비교하며, 선택·저장 전에는 바꾸지 않습니다.</div>
          {candidates.length === 0 && !busy && <button onClick={compare}>위치·다른 카메라 사진으로 후보 비교</button>}
          {busy && <div className="caption supporting">시간대 후보 비교 중…</div>}
          {notice && <div className="caption">{notice}</div>}
          {candidates.map((c) => (
            <div key={c.id} className="inspector-info zone-candidate">
              <div className="callout">{c.title}</div>
              {c.localReadings.length === 0
                ? <div className="caption">{c.noReadingsLine ?? "촬영 위치의 현지 시각 미확인"}</div>
                : c.localReadings.map((l) => <div key={l} className="headline">촬영 위치 기준 {l}</div>)}
              {c.projectedDay && <div className="caption">{c.projectedDay}</div>}
              <div className="caption">{c.utc}</div>
              <div className="caption supporting">{c.referenceLine}</div>
              <button onClick={() => use(c)}>이 후보로 미리보기</button>
            </div>
          ))}
        </div>
      )}
    </div>
  );
}
