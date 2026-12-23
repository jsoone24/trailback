import { useState } from "react";
import type { Core } from "../core/api";
import type { FoundPlace } from "../core/api";
import { Dialog } from "./Dialog";

/** 출발/도착 위치 바꾸기 (ArchiveStore.chooseHopEnd): a place found by name, or the name typed as it is. */
export function HopEndDialog({ core, tripID, side, name, canRename = true, center, onChoose, onType, onCancel }: {
  core: Core; tripID: string; side: "start" | "end"; name?: string; canRename?: boolean; center?: { latitude: number; longitude: number };
  onChoose(place: FoundPlace): void; onType(text: string): void; onCancel(): void;
}) {
  const [text, setText] = useState(name ?? "");
  const [found, setFound] = useState<FoundPlace[] | null>(null);
  const [busy, setBusy] = useState(false);
  const [error, setError] = useState("");
  const search = () => {
    if (!text.trim()) return;
    setBusy(true); setError("");
    core.searchPlaces({ text: text.trim(), tripID, ...(center ? { viewport: { ...center, latitudeSpan: 0.2, longitudeSpan: 0.2 } } : {}) }).then((r) => setFound(r.places)).catch((e) => setError((e as Error).message)).finally(() => setBusy(false));
  };
  return (
    <Dialog title={side === "start" ? "출발 위치 바꾸기" : "도착 위치 바꾸기"} onCancel={onCancel} width={460}>
      <div className="settings-group">
        <div className="settings-row">
          <input type="search" value={text} autoFocus placeholder="장소 이름" onChange={(e) => setText(e.target.value)} aria-label="장소 이름" style={{ flex: 1 }}
            onKeyDown={(e) => { if (e.key === "Enter") search(); }} />
          <button onClick={search} disabled={busy || !text.trim()}>찾기</button>
        </div>
        {error && <div className="settings-row caption error-text" role="alert">{error}</div>}
        {found && found.length === 0 && <div className="settings-row caption supporting">찾은 장소가 없습니다</div>}
        {found?.map((p) => (
          <button key={p.id} className="settings-row place-result" onClick={() => onChoose(p)}>
            <span>{p.title}</span><span className="supporting caption">{[p.kindLabel, p.detail].filter(Boolean).join(" · ")}</span>
          </button>
        ))}
      </div>
      <div className="dialog-buttons">
        <button onClick={onCancel}>취소</button>
        <button className="prominent" onClick={() => onType(text.trim())} disabled={!canRename || !text.trim()}>이 이름으로 두기</button>
      </div>
    </Dialog>
  );
}
