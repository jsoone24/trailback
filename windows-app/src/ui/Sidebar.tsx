import { useRef, useState } from "react";
import type { PhotoSource, TripSummary, WatchStatus } from "../core/api";
import { grouped, tripLine } from "./format";
import { showMenu, type MenuItem } from "./ContextMenu";

/** What the main area shows: 모든 사진, a trip, or one photo folder (the Mac's `navigation`). */
export type Place = { kind: "all" } | { kind: "trip"; id: string } | { kind: "source"; id: string };
export const samePlace = (a: Place, b: Place) => a.kind === b.kind && (a.kind === "all" || (a as any).id === (b as any).id);

/** SidebarView: 모든 사진, the library's trips newest first, and its photo folders. */
export function Sidebar({ place, photoCount, trips, sources, onSelect, onNewTrip, onEditTrip, onDeleteTrip, onAddFolder, onRescanFolder, onRemoveFolder, onRelinkFolder, watch, onToggleWatch, onWatchReport, onReroute, onStopRoute, analyzing, analyzingTrip, busy }: {
  place: Place;
  photoCount: number;
  trips: TripSummary[];
  sources: PhotoSource[];
  onSelect(place: Place): void;
  onNewTrip?(): void;
  onEditTrip?(id: string): void;
  onDeleteTrip?(id: string): void;
  onAddFolder?(): void;
  onRescanFolder?(source: PhotoSource): void;
  /** 폴더 다시 연결… (sources.relink). */
  onRelinkFolder?(source: PhotoSource): void;
  /** 새 사진 자동 추가: each folder's state, and the switch for it. */
  watch?: Record<string, WatchStatus>;
  onToggleWatch?(source: PhotoSource, enabled: boolean): void;
  /** 마지막 확인 결과 보기 (a folder whose watch has a report). */
  onWatchReport?(source: PhotoSource): void;
  onRemoveFolder?(source: PhotoSource): void;
  /** 경로 다시 찾기 / 경로 찾기 멈추기 from a trip's menu; `analyzing` is the run now going. */
  onReroute?(tripID: string): void;
  onStopRoute?(): void;
  analyzing?: boolean;
  /** The trip whose route is being found: a small spinner stands beside it (the Mac's 경로 찾는 중). */
  analyzingTrip?: string | null;
  busy?: boolean;
}) {
  const [showsTrips, setShowsTrips] = useFold("sidebar.trips.expanded");
  const [showsSources, setShowsSources] = useFold("sidebar.sources.expanded");
  const sorted = [...trips].sort((a, b) => b.start.localeCompare(a.start));
  const rows: Place[] = [{ kind: "all" },
    ...(showsTrips ? sorted.map((t) => ({ kind: "trip" as const, id: t.id })) : []),
    ...(showsSources ? sources.map((s) => ({ kind: "source" as const, id: s.id })) : [])];
  const nav = useRef<HTMLElement>(null);
  const move = (delta: number) => {
    const index = rows.findIndex((r) => samePlace(r, place));
    const next = rows[Math.min(rows.length - 1, Math.max(0, index + delta))];
    if (next) {
      onSelect(next);
      // The chosen row takes the focus, so a screen reader reads its name (the list is a roving-focus list).
      requestAnimationFrame(() => (nav.current?.querySelector('[role="option"][aria-selected="true"]') as HTMLElement | null)?.focus({ preventScroll: false }));
    }
  };
  const tripMenu = (trip: TripSummary, x: number, y: number) => {
    const items: MenuItem[] = [];
    // The 여행 menu's items that need nothing chosen inside the trip (SidebarView): the route run, then the name and dates.
    if (onReroute) items.push(analyzing ? { title: "경로 찾기 멈추기", run: onStopRoute ?? (() => {}) } : { title: "경로 다시 찾기", disabled: !!busy, run: () => onReroute(trip.id) });
    if (onEditTrip) items.push({ title: "이름·기간 편집…", run: () => onEditTrip(trip.id) });
    if (onDeleteTrip) items.push({ title: "", run: () => {}, divider: true }, { title: "여행 삭제…", destructive: true, run: () => onDeleteTrip(trip.id) });
    if (items.length) showMenu(x, y, items);
  };
  return (
    <nav ref={nav} className="sidebar" aria-label="보관함" tabIndex={0}
      onKeyDown={(e) => {
        if (e.key === "ArrowDown") { move(1); e.preventDefault(); }
        if (e.key === "ArrowUp") { move(-1); e.preventDefault(); }
      }}>
      <ul className="sidebar-list" role="listbox" aria-label="보관함">
        <li role="option" tabIndex={-1} aria-selected={place.kind === "all"} className={place.kind === "all" ? "selected" : ""} onClick={() => onSelect({ kind: "all" })}>
          <PhotosIcon />
          <div className="sidebar-text"><div className="sidebar-title">모든 사진</div></div>
          {photoCount > 0 && <span className="badge">{grouped(photoCount)}</span>}
        </li>
      </ul>
      <Header title="여행" open={showsTrips} toggle={setShowsTrips} />
      {showsTrips && sorted.length > 0 && (
        <ul className="sidebar-list" role="listbox" aria-label="여행">
          {sorted.map((trip) => {
            const selected = place.kind === "trip" && place.id === trip.id;
            return (
              <li key={trip.id} role="option" tabIndex={-1} aria-selected={selected} className={selected ? "selected" : ""}
                onClick={() => onSelect({ kind: "trip", id: trip.id })}
                onContextMenu={(e) => { e.preventDefault(); tripMenu(trip, e.clientX, e.clientY); }}
                title={`${trip.title}, 사진 ${grouped(trip.photoCount)}장`}>
                <MapIcon />
                <div className="sidebar-text">
                  <div className="sidebar-title">{trip.title}</div>
                  <div className="sidebar-subtitle">{trip.line ?? tripLine(trip)}</div>
                </div>
                {analyzingTrip === trip.id && <span className="spinner small" role="progressbar" aria-label="경로 찾는 중" title="경로 찾는 중" />}
              </li>
            );
          })}
        </ul>
      )}
      {showsTrips && onNewTrip && <button type="button" className="sidebar-action" onClick={onNewTrip}><span className="plus" aria-hidden="true">＋</span>새 여행…</button>}
      {(sources.length > 0 || onAddFolder) && <Header title="사진 폴더" open={showsSources} toggle={setShowsSources} />}
      {showsSources && sources.length > 0 && (
        <ul className="sidebar-list" role="listbox" aria-label="사진 폴더">
          {sources.map((source) => {
            const selected = place.kind === "source" && place.id === source.id;
            return (
              <li key={source.id} role="option" tabIndex={-1} aria-selected={selected} className={selected ? "selected" : ""}
                onClick={() => onSelect({ kind: "source", id: source.id })}
                onContextMenu={(e) => {
                  e.preventDefault();
                  const items: MenuItem[] = [];
                  // SidebarView's folder menu: import and relink, then the watch items, then removal.
                  const rule = () => { if (items.length && !items[items.length - 1].divider) items.push({ title: "", run: () => {}, divider: true }); };
                  if (onRescanFolder) items.push({ title: "새 사진 가져오기", disabled: !source.isAvailable, run: () => onRescanFolder(source) });
                  if (onRelinkFolder) items.push({ title: "폴더 다시 연결…", run: () => onRelinkFolder(source) });
                  if (onToggleWatch) {
                    rule();
                    const phase = watch?.[source.id]?.phase ?? "off";
                    if (phase === "off") items.push({ title: "자동 추가 켜기…", disabled: !source.isAvailable, run: () => onToggleWatch(source, true) });
                    else {
                      if (phase === "needsFolder") items.push({ title: "다시 허용…", run: () => onToggleWatch(source, true) });
                      items.push({ title: "자동 추가 끄기", run: () => onToggleWatch(source, false) });
                    }
                  }
                  if (onWatchReport && watch?.[source.id]?.hasReport) items.push({ title: "마지막 확인 결과 보기", run: () => onWatchReport(source) });
                  if (onRemoveFolder) { rule(); items.push({ title: "보관함에서 폴더 빼기…", destructive: true, run: () => onRemoveFolder(source) }); }
                  if (items.length) showMenu(e.clientX, e.clientY, items);
                }}
                title={source.isAvailable ? source.path : `폴더 연결 끊김: ${source.path}`}
                aria-label={[source.name, source.isAvailable ? "연결됨" : "연결 끊김", watch?.[source.id]?.label].filter(Boolean).join(", ")}>
                {source.isAvailable ? <DriveIcon /> : <WarningIcon />}
                <div className="sidebar-text"><div className="sidebar-title">{source.name}</div>
                  {watch?.[source.id]?.phase && watch[source.id].phase !== "off" && watch[source.id].label && <div className="sidebar-subtitle caption supporting">{watch[source.id].label}</div>}</div>
              </li>
            );
          })}
        </ul>
      )}
      {showsSources && onAddFolder && <button type="button" className="sidebar-action" onClick={onAddFolder}><span className="plus" aria-hidden="true">＋</span>사진 폴더 추가…</button>}
    </nav>
  );
}

function useFold(key: string): [boolean, () => void] {
  const [open, setOpen] = useState(() => localStorage.getItem(key) !== "false");
  return [open, () => { localStorage.setItem(key, String(!open)); setOpen(!open); }];
}

function Header({ title, open, toggle }: { title: string; open: boolean; toggle(): void }) {
  return (
    <button className="sidebar-header" onClick={toggle} aria-expanded={open} aria-label={title} aria-description="눌러서 접거나 펼칩니다" title={open ? `${title} 접기` : `${title} 펼치기`}>
      <span className={`chevron ${open ? "open" : ""}`} aria-hidden="true">›</span>{title}
    </button>
  );
}

const icon = (d: string) => () => (
  <svg className="sidebar-icon" width="16" height="16" viewBox="0 0 24 24" aria-hidden="true">
    <path d={d} fill="none" stroke="currentColor" strokeWidth="1.6" strokeLinejoin="round" strokeLinecap="round" />
  </svg>
);
const MapIcon = icon("M3 6l6-2 6 2 6-2v14l-6 2-6-2-6 2z M9 4v14 M15 6v14");
const PhotosIcon = icon("M4 7h13v11H4z M7 4h13v11 M7 15l3-3 2 2 2-2 3 3");
const DriveIcon = icon("M3 14h18v5H3z M5 14l3-8h8l3 8 M17 16.5h.01");
const WarningIcon = icon("M12 4l9 16H3z M12 10v4 M12 17h.01");
