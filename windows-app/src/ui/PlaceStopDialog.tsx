import { useState } from "react";
import type { Core, FoundPlace } from "../core/api";
import { Dialog } from "./Dialog";

/** 사진 없는 장소 추가: a place found by name, and the time it was there (HH:mm in the day's zone). */
export function PlaceStopDialog({ core, tripID, defaultTime, at, onAdd, onCancel }: {
  core: Core; tripID: string; defaultTime: string; /** A point picked on the map: only its name is asked. */ at?: { latitude: number; longitude: number };
  onAdd(place: FoundPlace, time: string): void; onCancel(): void;
}) {
  const [text, setText] = useState("");
  const [time, setTime] = useState(defaultTime);
  const [found, setFound] = useState<FoundPlace[] | null>(null);
  const [busy, setBusy] = useState(false);
  const [error, setError] = useState("");
  const search = () => {
    if (!text.trim()) return;
    setBusy(true); setError("");
    core.searchPlaces({ text: text.trim(), tripID }).then((r) => setFound(r.places)).catch((e) => setError((e as Error).message)).finally(() => setBusy(false));
  };
  const addHere = () => onAdd({ id: "map", title: text.trim(), kindLabel: "", kind: "tripPlace", coordinates: [at!.longitude, at!.latitude], cameraRadiusMetres: 0, nearbyPhotoIDs: [] } as FoundPlace, time);
  const valid = /^\d{2}:\d{2}$/.test(time);
  return (
    <Dialog title="사진 없는 장소 추가" onCancel={onCancel} width={460}>
      <div className="settings-group">
        <label className="settings-row"><span>있었던 시각</span>
          <input type="text" inputMode="numeric" pattern="[0-9]{2}:[0-9]{2}" value={time} onChange={(e) => setTime(e.target.value)} aria-label="시각 (시:분)" style={{ width: 70 }} />
        </label>
        <div className="settings-row">
          <input type="search" value={text} autoFocus placeholder="장소 이름" onChange={(e) => setText(e.target.value)}
            onKeyDown={(e) => { if (e.key === "Enter") { if (at) { if (valid && text.trim()) addHere(); } else search(); } }} aria-label="장소 이름" style={{ flex: 1 }} />
          {at
            ? <button className="prominent" onClick={addHere} disabled={!valid || !text.trim()}>추가</button>
            : <button onClick={search} disabled={busy || !text.trim()}>찾기</button>}
        </div>
        {error && <div className="settings-row caption error-text" role="alert">{error}</div>}
        {found && found.length === 0 && <div className="settings-row caption supporting">찾은 장소가 없습니다</div>}
        {found?.map((p) => (
          <button key={p.id} className="settings-row place-result" disabled={!valid} onClick={() => onAdd(p, time)}>
            <span>{p.title}</span><span className="supporting caption">{[p.kindLabel, p.detail].filter(Boolean).join(" · ")}</span>
          </button>
        ))}
      </div>
      <div className="dialog-buttons"><button onClick={onCancel}>취소</button></div>
    </Dialog>
  );
}
