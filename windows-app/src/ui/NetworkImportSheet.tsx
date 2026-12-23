import { useState } from "react";
import { Dialog } from "./Dialog";

export interface NetworkImportChoice { origin: "openStreetMap" | "other"; attribution?: string; license?: string; includeTransportWays: boolean }

/** 도로·선로·항로 자료 보관 (NetworkImportSheet): the source to keep with the result. */
export function NetworkImportSheet({ file, busy, onImport, onCancel }: { file: string; busy: boolean; onImport(choice: NetworkImportChoice): void; onCancel(): void }) {
  const [origin, setOrigin] = useState<"openStreetMap" | "other">("openStreetMap");
  const [attribution, setAttribution] = useState("");
  const [license, setLicense] = useState("");
  const [ways, setWays] = useState(true);
  const name = file.split(/[\\/]/).pop() ?? file;
  const valid = origin === "openStreetMap" || attribution.trim().length > 0;
  return (
    <Dialog title="도로·선로·항로 자료 보관" onCancel={onCancel} width={520}>
      <div className="headline">{name}</div>
      <p className="callout supporting">경로 결과에 남길 출처를 입력하세요. 이 자료가 여행 당시 도로 상태를 증명하지는 않습니다.</p>
      <div className="settings-group">
        <label className="settings-row"><span>자료 출처</span>
          <select value={origin} onChange={(e) => setOrigin(e.target.value as "openStreetMap" | "other")}>
            <option value="openStreetMap">OpenStreetMap</option><option value="other">기타</option>
          </select>
        </label>
        <label className="settings-row"><span>자료에 포함된 철도 선로·페리 항로도 보관</span>
          <input type="checkbox" className="switch" checked={ways} onChange={(e) => setWays(e.target.checked)} /></label>
        {origin === "other" && (
          <>
            <label className="settings-row"><span>출처·제공자</span><input value={attribution} placeholder="도로망 자료의 출처" aria-label="자료 출처" onChange={(e) => setAttribution(e.target.value)} /></label>
            <label className="settings-row"><span>라이선스 주소 (선택)</span><input value={license} placeholder="https://…" aria-label="라이선스 주소 (선택)" onChange={(e) => setLicense(e.target.value)} /></label>
          </>
        )}
      </div>
      <div className="dialog-buttons">
        <button onClick={onCancel}>취소</button>
        <button className="prominent" disabled={!valid || busy} onClick={() => onImport({ origin, attribution: attribution.trim() || undefined, license: license.trim() || undefined, includeTransportWays: ways })}>{busy ? "가져오는 중…" : "교통망 가져오기"}</button>
      </div>
    </Dialog>
  );
}
