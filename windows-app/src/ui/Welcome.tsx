/** WelcomeView: shown when no library is open. Creating a library comes with library.create. */
export function Welcome({ onOpen, onCreate, recent = [], onOpenRecent, notice, note }: { notice?: string; note?: string; onOpen(): void; onCreate?(): void; recent?: string[]; onOpenRecent?(path: string): void }) {
  return (
    <div className="welcome">
      <div className="welcome-body">
        <svg className="welcome-icon" width="40" height="40" viewBox="0 0 24 24" aria-hidden="true">
          <rect x="3" y="6" width="15" height="12" rx="2" fill="none" stroke="currentColor" strokeWidth="1.4" />
          <path d="M6 4h13a2 2 0 0 1 2 2v10" fill="none" stroke="currentColor" strokeWidth="1.4" />
          <path d="M5 16l4-4 3 3 2-2 3 3" fill="none" stroke="currentColor" strokeWidth="1.4" />
        </svg>
        <div className="welcome-titles">
          <h1>여행의 순간을 간직하세요.</h1>
          <p className="title3 supporting">사진과 장소, 그 사이의 이야기를 한곳에.</p>
        </div>
        <p className="supporting">PC나 외장 드라이브에 보관함을 만드세요. 원본을 옮기거나 복사하지 않고 사진 폴더를 연결할 수 있습니다.</p>
        <div className="welcome-buttons">
          {onCreate && <button className="prominent" onClick={onCreate} autoFocus>보관함 만들기…</button>}
          <button className={onCreate ? "" : "prominent"} onClick={onOpen} autoFocus={!onCreate}>보관함 열기…</button>
        </div>
        {recent.length > 0 && onOpenRecent && (
          <div className="welcome-recent">
            <div className="caption supporting">최근 보관함</div>
            {recent.slice(0, 5).map((p) => (
              <button key={p} type="button" className="link" title={p} onClick={() => onOpenRecent(p)}>{p.split(/[\\/]/).filter(Boolean).pop()?.replace(/\.(trailback|journeylibrary)$/, "") ?? p}</button>
            ))}
          </div>
        )}
        {notice && <p className="callout error-text" role="alert">{notice}</p>}
        {note && <p className="callout supporting" role="status">{note}</p>}
        <p className="callout supporting">사진과 기록은 내 기기에 보관됩니다.</p>
      </div>
    </div>
  );
}
