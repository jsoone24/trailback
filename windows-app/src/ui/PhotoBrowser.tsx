import { DateField } from "./DateField";
import { platform } from "../platform";
import { sendCommand } from "./commands";
import { isEnglish, locale } from "../i18n/index";
import { pressedLetter } from "./format";
import { SemanticSearch } from "./SemanticSearch";
import { useEffect, useRef, useState } from "react";
import type { Core, LibraryPhoto, PhotoDaysResult, PhotoSource, WatchStatus } from "../core/api";
import { PhotoTile } from "./PhotoTile";
import { PhotoPreview } from "./PhotoPreview";

/**
 * PhotoBrowserView: the library's photos by day, newest first, for 모든 사진 or one photo folder.
 * Search filters by what the core matches.
 */
export function PhotoBrowser({ core, title, source, changedPhotoCount, unavailable, onAddFolder, onShowInTrip, refresh,
  importSelection, onClearImportSelection, initialPhotoID, onRescan, busy, onSelectPhoto, groupsRAWCompanions = true, onRelink, inspector, watch, onToggleWatch, onMakeTrip }: {
  /** 이 사진의 여행 만들기…: the trip editor over this photo's day. */
  onMakeTrip?(photoID: string): void;
  /** 자동 추가 (PhotoSourceControls): this folder's watch state and the switch. */
  watch?: WatchStatus;
  onToggleWatch?(source: PhotoSource, on: boolean): void;
  /** The 사진 정보 toggle the Mac puts in the window toolbar (PhotoInspectorToggle). */
  inspector?: { shown: boolean };
  core: Core;
  title: string;
  source?: PhotoSource;
  changedPhotoCount: number;
  unavailable: PhotoSource[];
  onAddFolder?(): void;
  onShowInTrip(tripID: string, photoID: string): void;
  refresh: number;
  /** 추가한 사진 모아 보기: only these photos, until 가져오기 필터 해제. */
  importSelection?: string[] | null;
  onClearImportSelection?(): void;
  /** A photo to select and scroll to once shown (the import report's examples). */
  initialPhotoID?: string | null;
  /** 새 사진 가져오기 in a folder's header. */
  onRescan?(source: PhotoSource): void;
  busy?: boolean;
  /** The selection, for 사진 정보. */
  onSelectPhoto?(id: string | null): void;
  /** 보기 > RAW+JPEG를 한 장으로 보기 (on by default, as on the Mac). */
  groupsRAWCompanions?: boolean;
  /** 폴더 다시 연결… for a folder that is not connected. */
  onRelink?(source: PhotoSource): void;
}) {
  const [result, setResult] = useState<PhotoDaysResult | null>(null);
  const [error, setError] = useState<string | null>(null);
  const [search, setSearch] = useState("");
  const [query, setQuery] = useState("");
  // 의미로 찾기: the matches stand in for the search until the words change.
  const [semantic, setSemantic] = useState<string[] | null>(null);
  const [semanticMatches, setSemanticMatches] = useState<{ photoID: string; reviewID?: string }[] | null>(null);
  useEffect(() => setSemantic(null), [query]);
  const [selectedID, setSelectedIDState] = useState<string | null>(null);
  const setSelectedID = (id: string | null) => { setSelectedIDState(id); onSelectPhoto?.(id); };
  const [previewing, setPreviewing] = useState<LibraryPhoto | null>(null);
  // 모든 사진's 전체 / 월 / 날짜 (PhotoDateControls), kept across launches like the Mac's.
  const dated = !source && !importSelection;
  const [dateMode, setDateModeState] = useState<DateMode>(() => (localStorage.getItem("photos.dateMode") as DateMode) || "all");
  const [dayKey, setDayKeyState] = useState<string | null>(() => localStorage.getItem("photos.dayKey"));
  const setDateMode = (m: DateMode) => { localStorage.setItem("photos.dateMode", m); setDateModeState(m); };
  const setDayKey = (k: string) => { localStorage.setItem("photos.dayKey", k); setDayKeyState(k); };
  // Every day with photos and its count: from the whole list, read once when a month or day is shown.
  const [dayIndex, setDayIndex] = useState<Map<string, number> | null>(null);
  const mode: DateMode = dated && !query ? dateMode : "all";
  const grid = useRef<HTMLDivElement>(null);
  const searchBox = useRef<HTMLInputElement>(null);

  // Typing waits 150 ms before searching, as the Mac's search field does.
  useEffect(() => { const t = setTimeout(() => setQuery(search.trim()), 150); return () => clearTimeout(t); }, [search]);
  useEffect(() => {
    let live = true;
    const key = mode === "all" ? null : dayKey ?? [...(dayIndex?.keys() ?? [])].filter((k) => k !== "undated").sort().at(-1) ?? null;
    if (mode !== "all" && !key) { if (!dayIndex) return; }
    const range = mode === "day" && key ? { day: key } : mode === "month" && key && key !== "undated" ? { month: key.slice(0, 7) } : {};
    core.photoDays({ sourceID: source?.id, search: semantic ? undefined : query || undefined, photoIDs: semantic ?? importSelection ?? undefined, ...(semanticMatches ? { semanticMatches } : {}), groupsRAWCompanions, ...range })
      .then((r) => {
        if (!live) return;
        setResult(r); setError(null);
        if (mode === "all" && dated && !query) setDayIndex(new Map(r.days.map((d) => [d.id, d.photoCount])));
        if (mode !== "all" && !dayKey && key) setDayKey(key);
      })
      .catch((e) => { if (live) setError((e as Error).message); });
    return () => { live = false; };
  }, [core, source?.id, query, refresh, importSelection, groupsRAWCompanions, mode, dayKey, dayIndex === null, semantic, semanticMatches]);
  // A month or day shown first: the days with photos come from the whole list once.
  useEffect(() => {
    if (!dated || mode === "all" || dayIndex) return;
    let live = true;
    core.photoDays({ groupsRAWCompanions }).then((r) => { if (live) setDayIndex(new Map(r.days.map((d) => [d.id, d.photoCount]))); }).catch(() => undefined);
    return () => { live = false; };
  }, [core, dated, mode, dayIndex, groupsRAWCompanions, refresh]);
  useEffect(() => {
    if (!initialPhotoID || !result) return;
    setSelectedID(initialPhotoID);
    requestAnimationFrame(() => grid.current?.querySelector(`[data-photo="${initialPhotoID}"]`)?.scrollIntoView({ block: "center" }));
  }, [initialPhotoID, result]);
  useEffect(() => {
    const key = (e: KeyboardEvent) => {
      // Not behind a sheet or an alert (the Mac's command is off while one is open); again at once when it closes.
      if (document.querySelector('[role="dialog"], [role="alertdialog"]')) return;
      if ((e.ctrlKey || e.metaKey) && pressedLetter(e) === "f") { e.preventDefault(); searchBox.current?.focus(); }
    };
    window.addEventListener("keydown", key);
    return () => window.removeEventListener("keydown", key);
  }, []);

  const photos = result?.days.flatMap((d) => d.photos) ?? [];
  const select = (id: string) => setSelectedID(id);
  // The selected photo is scrolled into view once its day is on the page (days far from the window are not drawn).
  useEffect(() => {
    if (!selectedID) return;
    const id = requestAnimationFrame(() => grid.current?.querySelector(`[data-photo="${selectedID}"]`)?.scrollIntoView({ block: "nearest" }));
    return () => cancelAnimationFrame(id);
  }, [selectedID]);
  const columns = () => {
    const first = grid.current?.querySelector<HTMLElement>(".library-grid");
    if (!first) return 1;
    return Math.max(1, getComputedStyle(first).gridTemplateColumns.split(" ").length);
  };
  const keys = (e: React.KeyboardEvent) => {
    if ((e.target as HTMLElement).tagName === "INPUT") return;
    const index = photos.findIndex((p) => p.photoID === selectedID);
    const sideways = e.key === "ArrowRight" ? 1 : e.key === "ArrowLeft" ? -1 : 0;
    const rows = e.key === "ArrowDown" ? 1 : e.key === "ArrowUp" ? -1 : 0;
    if (sideways) {
      const next = photos[Math.min(photos.length - 1, Math.max(0, index < 0 ? 0 : index + sideways))];
      if (next) select(next.photoID);
      e.preventDefault();
    } else if (rows) {
      // PhotoGridNavigation: one displayed row, the same column when it exists; past a day's last row the neighbouring day's
      // first (or last) row; at the very first or last row nothing changes; with nothing selected, the first or last photo.
      const target = gridTarget(index < 0 ? null : index, rows, (result?.days ?? []).map((d) => d.photos.length), columns());
      if (target !== null && photos[target]) select(photos[target].photoID);
      e.preventDefault();
    } else if (e.key === " " && index >= 0) {
      setPreviewing(photos[index]); e.preventDefault();
    }
  };

  const heading = query ? "검색 결과" : title;
  return (
    <div className="browser" onKeyDown={keys}>
      <header className="browser-header">
        <div className="browser-titles">
          <h1 className="browser-title">{heading}</h1>
          {result && <div className="callout supporting tabular" title={result.help}>{result.line}</div>}
          {!source && unavailable.map((s) => (
            <div key={s.id} className="callout supporting" title={s.path}>⚠ {s.name} 연결 끊김 · 미리보기로 표시
              {onRelink && <> · <button type="button" className="link-button" onClick={() => onRelink(s)}>폴더 다시 연결…</button></>}</div>
          ))}
          {!source && changedPhotoCount > 0 && (
            <div className="callout supporting">원본이 바뀐 사진 {changedPhotoCount.toLocaleString(locale)}장 · 사진 정보에서 확인</div>
          )}
        </div>
        {importSelection && onClearImportSelection && <button onClick={onClearImportSelection}>✕ 가져오기 필터 해제</button>}
        {source && (
          <div className="source-controls">
            <span title={source.path}>{source.isAvailable ? "연결됨" : "⚠ 폴더 연결 끊김"}</span>
            {source.isAvailable && onRescan && <button onClick={() => onRescan(source)} disabled={busy}>새 사진 가져오기</button>}
            {!source.isAvailable && onRelink && <button onClick={() => onRelink(source)} disabled={busy}>폴더 다시 연결…</button>}
            {onToggleWatch && (!watch || watch.phase === "off"
              ? <button onClick={() => onToggleWatch(source, true)} disabled={!source.isAvailable}
                  title={source.isAvailable ? "이 PC에서 사진 폴더를 허용하고 새 파일을 자동으로 추가합니다." : "사진 폴더를 먼저 다시 연결하세요."}>자동 추가 켜기…</button>
              : watch.phase === "needsFolder" && source.isAvailable
                ? <button onClick={() => onToggleWatch(source, true)} title={watchHelp(watch)}>⚠ 다시 허용…</button>
                : <span className="supporting" title={watchHelp(watch)}>{watch.phase === "needsFolder" ? "⚠ " : ""}{watch.label}</span>)}
          </div>
        )}
        <input ref={searchBox} className="search" type="search" placeholder="사진 검색" value={search}
          onChange={(e) => setSearch(e.target.value)} aria-label="사진 검색" />
        {inspector && <button type="button" className={inspector.shown ? "on" : ""} aria-pressed={inspector.shown}
          title={inspector.shown ? "사진 정보 닫기 · 오른쪽 패널을 닫습니다" : "사진 정보 보기 · 고른 사진의 정보를 오른쪽 패널에 엽니다"}
          onClick={() => sendCommand("toggleInspector")}>사진 정보</button>}
        {core.supports("photos.semanticSearch") && <SemanticSearch core={core} query={query} onResult={(m) => { setSemantic(m ? m.map((x) => x.photoID) : null); setSemanticMatches(m ? m.map((x) => ({ photoID: x.photoID, reviewID: x.reviewID })) : null); }} />}
      </header>
      {dated && (
        <PhotoDateControls mode={dateMode} dayKey={dayKey} index={dayIndex} dayTitle={mode === "day" ? result?.days[0]?.title : undefined}
          onMode={(m) => {
            setDateMode(m);
            if (m !== "all" && (!dayKey || (dayKey === "undated" && !dayIndex?.has("undated")))) {
              const last = [...(dayIndex?.keys() ?? [])].filter((k) => k !== "undated").sort().at(-1);
              if (last) setDayKey(last);
            }
            if (m === "month" && dayKey === "undated") setDayKey(new Date().toISOString().slice(0, 10));
          }}
          onDay={(k, m) => { setDayKey(k); if (m) setDateMode(m); }} />
      )}
      {error ? (
        <div className="unavailable"><p className="supporting">{error}</p></div>
      ) : !result ? (
        <div className="unavailable"><div className="spinner" aria-hidden="true" /></div>
      ) : photos.length === 0 ? (
        query ? (
          <div className="unavailable"><h2>“{query}”에 대한 결과 없음</h2><p className="supporting">다른 검색어를 입력해 보세요.</p></div>
        ) : mode !== "all" ? (
          <div className="unavailable"><h2>선택한 기간에 사진이 없습니다</h2><p className="supporting">다른 날짜를 고르거나 ‘전체’로 돌아가세요.</p></div>
        ) : (
          <div className="unavailable">
            <h2>사진으로 여행을 시작하세요</h2>
            <p className="supporting">사진이 있는 폴더를 추가하세요. 원본은 그대로 두고, 사진 정보와 작은 미리보기만 보관합니다.</p>
            {onAddFolder && <button onClick={onAddFolder}>사진 폴더 추가…</button>}
          </div>
        )
      ) : (
        <div className="browser-scroll" ref={grid} tabIndex={0} aria-label="사진">
          {result.days.map((day, index) => (
            <LazyDay key={day.id} eager={index < 4} count={day.photos.length} scroller={grid} force={day.photos.some((p) => p.photoID === selectedID || p.photoID === initialPhotoID)}>
              {() => (<>
              {result.days.length > 1 && (
                <div className="browser-day-head">
                  <h2 className="browser-day-title">{day.title}</h2>
                  <span className="callout supporting">{day.photoCount.toLocaleString(locale)}장</span>
                </div>
              )}
              <div className="library-grid">
                {day.photos.map((photo) => (
                  <PhotoTile key={photo.photoID} photo={photo} selected={photo.photoID === selectedID}
                    onSelect={() => { setSelectedID(photo.photoID); grid.current?.focus(); }}
                    onOpen={() => setPreviewing(photo)}
                    menu={[
                      { title: "크게 보기 · Space", run: () => setPreviewing(photo) },
                      { title: `${navigator.userAgent.includes("Windows") ? "탐색기" : "파일 관리자"}에서 원본 보기`, disabled: photo.missing, run: () => void core.photoInfo(photo.photoID).then((i) => platform.reveal(i.path)).catch(() => {}) },
                      ...(photo.tripID ? [{ title: "이 여행에서 보기", run: () => onShowInTrip(photo.tripID!, photo.photoID) }]
                        : onMakeTrip ? [{ title: "이 사진의 여행 만들기…", disabled: busy, run: () => onMakeTrip(photo.photoID) }] : []),
                    ]} />
                ))}
              </div>
              </>)}
            </LazyDay>
          ))}
        </div>
      )}
      {previewing && (
        <PhotoPreview core={core} photo={{ photoID: previewing.photoID, filename: previewing.filename, thumbPath: previewing.thumbPath, localTime: previewing.localTimestamp, locationBasis: "", placement: "" }}
          onClose={() => setPreviewing(null)}
          onStep={(d) => {
            const i = photos.findIndex((p) => p.photoID === previewing.photoID);
            const next = photos[i + d];
            if (next) { setPreviewing(next); setSelectedID(next.photoID); }
          }} />
      )}
    </div>
  );
}

/**
 * One day of the grid, drawn only while it is near the window: 20,000 photos are 20,000 images and 80,000 page
 * nodes otherwise. A day that is off screen keeps the height it had (or an estimate from the column count).
 */
function LazyDay({ count, eager, scroller, force, children }: { count: number; eager: boolean; scroller: React.RefObject<HTMLDivElement | null>; force: boolean; children: () => React.ReactNode }) {
  const box = useRef<HTMLElement | null>(null);
  const height = useRef(0);
  const [near, setNear] = useState(force || eager);
  useEffect(() => {
    const el = box.current, root = scroller.current;
    if (!el || !root || typeof IntersectionObserver === "undefined") { setNear(true); return; }
    const seen = new IntersectionObserver((e) => setNear(e[e.length - 1].isIntersecting), { root, rootMargin: "1500px 0px" });
    seen.observe(el);
    return () => seen.disconnect();
  }, [scroller]);
  const drawn = near || force;
  useEffect(() => { if (drawn && box.current) height.current = box.current.offsetHeight; });
  const width = scroller.current?.clientWidth ?? 1000;
  const columns = Math.max(1, Math.floor((width - 48 + 4) / 116));
  const estimate = 56 + Math.ceil(count / columns) * 116;
  return (
    <section ref={box} className="browser-day" style={drawn ? undefined : { minHeight: height.current || estimate }}>
      {drawn ? children() : null}
    </section>
  );
}

type DateMode = "all" | "month" | "day";

/** PhotoDateControls: 전체 / 월 / 날짜, the days with photos before and after, a date field, 달력 and 날짜 미확인. */
function PhotoDateControls({ mode, dayKey, index, dayTitle, onMode, onDay }: {
  mode: DateMode; dayKey: string | null; index: Map<string, number> | null; dayTitle?: string;
  onMode(mode: DateMode): void; onDay(key: string, mode?: DateMode): void;
}) {
  const [calendar, setCalendar] = useState(false);
  const keys = [...(index?.keys() ?? [])].filter((k) => k !== "undated").sort();
  const key = dayKey ?? "";
  const before = keys.filter((k) => k < key).at(-1), after = keys.find((k) => k > key);
  return (
    <div className="photo-date-controls">
      <div className="photo-date-row">
        <span className="photo-date-label">사진 시간 범위</span>
        <div className="segmented" role="radiogroup" aria-label="사진 시간 범위">
          {(["all", "month", "day"] as DateMode[]).map((m) => (
            <button key={m} type="button" role="radio" aria-checked={mode === m} className={mode === m ? "on" : ""} onClick={() => onMode(m)}>
              {m === "all" ? "전체" : m === "month" ? "월" : "날짜"}
            </button>
          ))}
        </div>
        {mode !== "all" && dayKey !== "undated" && <>
          <button type="button" className="icon-button" aria-label="사진 있는 이전 날" title="사진 있는 이전 날" disabled={!before} onClick={() => before && onDay(before)}>‹</button>
          <span className="photo-date-label">날짜</span>
          <DateField label="날짜" value={dayKey ?? ""} onChange={onDay} />
          <button type="button" className="icon-button" aria-label="사진 있는 다음 날" title="사진 있는 다음 날" disabled={!after} onClick={() => after && onDay(after)}>›</button>
        </>}
        <span className="photo-date-anchor">
          <button type="button" onClick={() => setCalendar((c) => !c)} aria-haspopup="dialog"><svg width="14" height="14" viewBox="0 0 16 16" aria-hidden="true" style={{ verticalAlign: "-2px", marginRight: 5 }}><rect x="2" y="3" width="12" height="11" rx="2" fill="none" stroke="currentColor" strokeWidth="1.3" /><path d="M2 6.5h12M5 1.8v2.4M11 1.8v2.4" stroke="currentColor" strokeWidth="1.3" fill="none" /></svg>달력</button>
          {calendar && <MonthPicker index={index} selected={dayKey ?? keys.at(-1) ?? new Date().toISOString().slice(0, 10)}
            onSelect={(k) => { onDay(k, "day"); setCalendar(false); }} onClose={() => setCalendar(false)} />}
        </span>
        {index?.has("undated") && <button type="button" onClick={() => onDay("undated", "day")}>날짜 미확인</button>}
      </div>
      {mode !== "all" && (
        <div className="photo-date-caption">
          <span className="callout">{dayKey === "undated" ? "촬영 날짜 미확인" : mode === "month" ? (dayKey ?? "").slice(0, 7) : dayTitle ?? dayKey}</span>
          <span className="caption supporting">저장한 시각 보정·직접 지정 반영</span>
        </div>
      )}
    </div>
  );
}

/** PhotoMonthPicker: a month's days from Sunday, each with its photo count; one click shows that day. */
function MonthPicker({ index, selected, onSelect, onClose }: { index: Map<string, number> | null; selected: string;
  onSelect(key: string): void; onClose(): void }) {
  const [month, setMonth] = useState(() => selected.slice(0, 7));
  useEffect(() => {
    const key = (e: KeyboardEvent) => { if (e.key === "Escape") onClose(); };
    const away = () => onClose();
    window.addEventListener("keydown", key); window.addEventListener("mousedown", away);
    return () => { window.removeEventListener("keydown", key); window.removeEventListener("mousedown", away); };
  }, [onClose]);
  const [y, m] = month.split("-").map(Number);
  const offset = new Date(Date.UTC(y, m - 1, 1)).getUTCDay();
  const count = new Date(Date.UTC(y, m, 0)).getUTCDate();
  const step = (by: number) => { const d = new Date(Date.UTC(y, m - 1 + by, 1)); setMonth(d.toISOString().slice(0, 7)); };
  const cells: (string | null)[] = [...Array(offset).fill(null), ...Array.from({ length: count }, (_, i) => `${month}-${String(i + 1).padStart(2, "0")}`)];
  return (
    <div className="month-picker" role="dialog" aria-label="달력" onMouseDown={(e) => e.stopPropagation()}>
      <div className="month-picker-head">
        <button type="button" className="icon-button" aria-label="이전 달" onClick={() => step(-1)}>‹</button>
        <span className="title3">{isEnglish ? new Date(Date.UTC(y, m - 1, 1)).toLocaleDateString("en-US", { month: "long", year: "numeric", timeZone: "UTC" }) : `${y}년 ${m}월`}</span>
        <button type="button" className="icon-button" aria-label="다음 달" onClick={() => step(1)}>›</button>
      </div>
      <div className="month-picker-grid">
        {[0, 1, 2, 3, 4, 5, 6].map((d) => <span key={d} className="caption supporting">{new Date(Date.UTC(2023, 0, 1 + d)).toLocaleDateString(locale, { weekday: isEnglish ? "short" : "narrow", timeZone: "UTC" })}</span>)}
        {cells.map((k, i) => {
          if (!k) return <span key={i} aria-hidden="true" />;
          const photos = index?.get(k) ?? 0;
          return (
            <button key={k} type="button" className={k === selected ? "month-day selected" : "month-day"} aria-label={`${k}, 사진 ${photos}장`}
              aria-pressed={k === selected} onClick={() => onSelect(k)}>
              <span className="headline">{Number(k.slice(8))}</span>
              <span className="caption supporting">{photos ? `${photos.toLocaleString(locale)}장` : "\u00a0"}</span>
            </button>
          );
        })}
      </div>
    </div>
  );
}

function watchHelp(state: WatchStatus): string {
  const lines = [state.message ?? ""];
  if ((state.pending ?? 0) > 0) lines.push(`확인 대기 중인 파일 ${state.pending}개`);
  if ((state.added ?? 0) > 0) lines.push(`이번에 추가한 파일 ${state.added}개`);
  lines.push("앱이 열려 있는 동안 확인하며 원본은 그대로 둡니다. 끄거나 다시 허용하려면 사이드바에서 폴더를 오른쪽 클릭하세요.");
  return lines.filter(Boolean).join("\n");
}

/** PhotoGridNavigation.targetIndex: row moves over independently wrapped sections (one per day). */
export function gridTarget(current: number | null, direction: 1 | -1, sectionCounts: number[], columns: number): number | null {
  if (columns <= 0) return null;
  const sections: { start: number; count: number }[] = [];
  let total = 0;
  for (const count of sectionCounts) { if (count > 0) sections.push({ start: total, count }); total += Math.max(0, count); }
  if (total === 0) return null;
  const at = current === null ? -1 : sections.findIndex((s) => current >= s.start && current < s.start + s.count);
  if (at < 0) return direction > 0 ? 0 : total - 1;
  const section = sections[at], offset = current! - section.start;
  const column = offset % columns, targetRow = Math.floor(offset / columns) + direction;
  const rowCount = Math.floor((section.count - 1) / columns) + 1;
  if (targetRow >= 0 && targetRow < rowCount) { const rowStart = targetRow * columns; return section.start + rowStart + Math.min(column, section.count - rowStart - 1); }
  const target = sections[at + direction];
  if (!target) return null;
  const rowStart = direction > 0 ? 0 : Math.floor((target.count - 1) / columns) * columns;
  return target.start + rowStart + Math.min(column, target.count - rowStart - 1);
}
