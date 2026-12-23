import { Thumb } from "./Thumb";
import { isEnglish, locale } from "../i18n/index";
import { Fragment, useEffect, useRef, useState } from "react";
import type { Suggestion, PlaceStop, DayItineraryResult, DayPhoto, DaySummary, FollowUp, HopInfo, HopModeRaw, LandmarkVisit, ItineraryEntry, RunOption, GapPhoto, LandingGap, SignSuggestion } from "../core/api";
import { showMenu } from "./ContextMenu";
import { JournalNote, Markdown } from "./JournalNote";
import { blocks as readBlocks } from "./markdown";
import { platform } from "../platform";
import { dayColor } from "../map/lineStyle";
import { grouped, zonedParts } from "./format";

/**
 * A day's itinerary (RecallDayTimelineView): the day's header, then each group of photos or time zone
 * change in time order, with the place it belongs to as a heading where that changes. Move rows between
 * groups, the "?" hops and editing come as the core sends them.
 */
export function Itinerary({ signs, onSign, day, entries, photos, warning, dark, selectedPhotoID, onSelect, onOpen, journal, newNoteID, notes, onShowHop, litRow, onHopMode, onSetTime, timeEditRequest, onShowInfo, onPlace, onRevertHop, onRemovePhotos, onTray, onHide, dayOptions, suggestions, onSuggestion, onSplitMoves, onNotFlight, onRenameBlock, otherNames, placeStops, onPlaceStop, landmarks, onLandmark, onDrawHop, onEraseRoute, runOptions, onRunOption, runRange, followUps, onAnswer, invitation, onGapNote, onGapRoute, gapPhotos, moving, onMove, onShowOnMap, onShowPoint, onReturnDay, onHopEnd, picked, onShiftGroup }: {
  onShiftGroup?(photos: DayPhoto[], seconds: number): void;
  /** Photos picked with Ctrl-click or Shift-click to move together (ItineraryState.picked). */
  picked?: Set<string>;
  invitation?: string | null;
  day: DaySummary;
  entries: ItineraryEntry[];
  photos: DayPhoto[];
  warning?: string;
  dark: boolean;
  selectedPhotoID: string | null;
  /** extend: Shift was held (새 묶음 moves its end there). */
  onSelect(id: string, extend?: boolean, toggle?: boolean): void;
  onOpen(photo: DayPhoto): void;
  journal?: DayItineraryResult["journal"];
  /** 이 자리에 글 쓰기: a memo in front of this photo group (the day's end without one). */
  onGapNote?(beforePhotoID?: string): void;
  /** 경로: draw a route by hand from the last photo before the gap to the first photo after it. */
  onGapRoute?(startPhotoID: string, endPhotoID: string): void;
  /** 옮기기 상태: the gaps the moving photos can land in, the one the box is at and what letting go does. */
  moving?: { gaps: LandingGap[]; active: string | null; hover(id: string | null): void; land(gap: LandingGap): void; cancel(): void };
  /** 일정에서 옮기기 (사진 옵션): begin moving these photos. */
  onMove?(photos: DayPhoto[]): void;
  /** 사진: the photos a gap offers (gap.photos) and putting the chosen ones in (trip.addPhotos). */
  gapPhotos?: { load(beforePhotoID?: string, afterPhotoID?: string): Promise<GapPhoto[]>; add(ids: string[]): Promise<void> };
  /** The memo just added, which takes the focus. */
  newNoteID?: string | null;
  /** What a memo's own controls do; absent when the day takes no writing. */
  notes?: {
    /** false when the write failed (the failure is already shown): quitting then asks first. */
    save(cellID: string, text: string): Promise<void | boolean>;
    move(cellID: string, by: number): void;
    remove(cellID: string): void;
    /** Left with words in it. */
    done?(cellID: string): void;
    /** 사진·파일 넣기: ask for files and give back the Markdown that shows them. */
    attach?(dropped?: string[], pasted?: File[]): Promise<string[]>;
  };
  /** One click (or Return) on a hop's words shows its stretch on the map. */
  onShowHop?(entry: ItineraryEntry): void;
  /** The row the map last sent the owner to, lit for a moment (RecallLitMark). */
  litRow?: string | null;
  /** The hop's mode menu (hop.setMode); absent when modes cannot be saved. */
  onHopMode?(entry: ItineraryEntry, mode?: HopModeRaw, name?: string): void;
  /** 시간 바꾸기: the photo's new clock "HH:mm:ss" on its own date, read in the day's zone (photo.setTime). */
  onSetTime?(photo: DayPhoto, clock: string): void;
  /** 여행 > 선택한 사진 > 시간 바꾸기 asked for this photo's time field (a new token each time). */
  timeEditRequest?: { photoID: string; token: number } | null;
  /** 사진 정보 from a photo's options. */
  onShowInfo?(photo: DayPhoto): void;
  /** 지도에서 위치 옮기기 for a photo. */
  onPlace?(photo: DayPhoto, acting?: DayPhoto[]): void;
  /** 자동 경로로 되돌리기 for a hop (hop.revert). */
  onRevertHop?(entry: ItineraryEntry): void;
  /** 경로 그리기 from a hop's menu (a new drawing, or the route drawn over it opened again), 경로 지우기 for a drawn route. */
  onDrawHop?(entry: ItineraryEntry): void;
  onEraseRoute?(entry: ItineraryEntry): void;
  /** 여행에서 빼기 (trip.removePhotos). */
  onRemovePhotos?(photos: DayPhoto[]): void;
  onTray?(photos: DayPhoto[], held: boolean): void;
  onHide?(photos: DayPhoto[], hidden: boolean): void;
  /** 이동 나누기 on a hop that lies inside a saved join (move.join apart). */
  onSplitMoves?(start: string, end: string, apart: boolean, takesPhotos?: boolean): void;
  /** 비행이 아니에요: the day is saved as having no flight (day.setUnusedMode). */
  onNotFlight?(): void;
  /** 장소 블록 이름 바꾸기 (block.rename): the entry's heading, with the place stop that names it if there is one. */
  onRenameBlock?(entry: ItineraryEntry, name: string, namerID?: string): void;
  /** 지도에서 보기: the photo's menu takes the map to it. */
  onShowOnMap?(photo: DayPhoto): void;
  onShowPoint?(longitude: number, latitude: number): void;
  onReturnDay?(photos: DayPhoto[]): void;
  /** 출발/도착 위치 바꾸기: the photos of the group the end points at, and the name its header shows. */
  onHopEnd?(entry: ItineraryEntry, side: "start" | "end", groupPhotoIDs: string[], name?: string): void;
  /** 이날 기록 옵션 (the ⋯ menu over the day): 사진 묶음 처음대로, 원래대로 복원. */
  dayOptions?: { realign(): void; restorePoints(): Promise<{ revisionID: string; title: string }[]>; restore(revisionID: string): void };
  /** 공항·명소 제안 행 and what can be done with them. */
  suggestions?: Suggestion[];
  onSuggestion?: { accept(s: Suggestion): void; dismiss(s: Suggestion): void; acceptAll(): void };
  /** 기타 이동 이름 recently used (hop.otherNames). */
  otherNames?: string[];
  /** 사진 없는 장소 rows, and what can be done with them. */
  placeStops?: PlaceStop[];
  onPlaceStop?: { rename(stop: PlaceStop, name: string): void; remove(stop: PlaceStop): void; add(): void; moveTo?(stop: PlaceStop): void };
  /** 랜드마크 방문 질문, by the visit a context row stands for. */
  landmarks?: Map<string, LandmarkVisit>;
  onLandmark?(visit: LandmarkVisit, decision: "confirmed" | "rejected" | "chose", alternativeKey?: string): void;
  /** The 묶음 items of a photo's options (journal.runOptions), and what choosing one does. */
  runOptions?(photo: DayPhoto): Promise<RunOption[]>;
  onRunOption?(option: RunOption): void;
  /** The photos 새 묶음 would put in the new block, checked while it asks. */
  runRange?: Set<string> | null;
  /** Questions after 묶음 합치기, each under the block holding its photo. */
  followUps?: FollowUp[];
  onAnswer?(followUp: FollowUp, accept: boolean): void;
  /** 간판 글자로 추정: the row under the photo the text was read in (RecallPhotoGallery.signSuggestion). */
  signs?: SignSuggestion[];
  onSign?: { accept(photoID: string, wholeBlock?: boolean): void; dismiss(photoID: string): void };
}) {
  const byID = new Map(photos.map((p) => [p.photoID, p]));
  const color = dayColor(day, dark ? "dark" : "light");
  let lastPlace: string | undefined;
  return (
    <div className="itinerary">
      <DayHeader day={day} photos={photos} options={dayOptions} />
      {journal?.title && <h3 className="journal-heading title3 selectable">{journal.title}</h3>}
      {journal?.narrative && entries.every((e) => e.kind !== "note") && <p className="journal-narrative selectable">{journal.narrative}</p>}
      {warning && <p className="itinerary-warning supporting">{warning}</p>}
      {invitation && <p className="itinerary-invitation supporting">{invitation}</p>}
      {entries.length === 0 && <div className="story-empty supporting">이날 찍은 사진이 없습니다</div>}
      {onSuggestion && (suggestions?.length ?? 0) > 1 && <div className="place-stop-add caption"><button className="link-button" onClick={onSuggestion.acceptAll}>제안 {suggestions!.length}곳 모두 일정에 추가</button></div>}
      {entries.length === 0 && (suggestions ?? []).map((x) => <SuggestionRow key={x.id} item={x} onShow={onShowPoint ? () => onShowPoint(x.longitude, x.latitude) : undefined} onAccept={onSuggestion ? () => onSuggestion.accept(x) : undefined} onDismiss={onSuggestion ? () => onSuggestion.dismiss(x) : undefined} />)}
      {onPlaceStop && <div className="place-stop-add caption"><button className="link-button" onClick={onPlaceStop.add}>＋ 사진 없는 장소 추가…</button></div>}
      {entries.length === 0 && (placeStops ?? []).map((st) => <PlaceStopRow key={st.id} stop={st} onRename={onPlaceStop ? (n) => onPlaceStop.rename(st, n) : undefined} onRemove={onPlaceStop ? () => onPlaceStop.remove(st) : undefined} onMoveTo={onPlaceStop?.moveTo ? () => onPlaceStop.moveTo!(st) : undefined} />)}
      {moving && <LandingBox gap={moving.gaps.find((g) => g.kind === "between" && g.place === "start")} moving={moving} />}
      {entries.map((entry, index) => {
        const stops = (placeStops ?? []).filter((st) => st.time >= entry.start && (index === entries.length - 1 || st.time < entries[index + 1].start));
        const before = index === 0 ? (placeStops ?? []).filter((st) => st.time < entry.start) : [];
        const suggestionRows = (from: string | null, to: string | null) => (suggestions ?? []).filter((x) => (from === null || x.time >= from) && (to === null || x.time < to)).map((x) => <SuggestionRow key={x.id} item={x} onShow={onShowPoint ? () => onShowPoint(x.longitude, x.latitude) : undefined} onAccept={onSuggestion ? () => onSuggestion.accept(x) : undefined} onDismiss={onSuggestion ? () => onSuggestion.dismiss(x) : undefined} />);
        const stopRows = (list: PlaceStop[]) => list.map((st) => <PlaceStopRow key={st.id} stop={st} onRename={onPlaceStop ? (n) => onPlaceStop.rename(st, n) : undefined} onRemove={onPlaceStop ? () => onPlaceStop.remove(st) : undefined} onMoveTo={onPlaceStop?.moveTo ? () => onPlaceStop.moveTo!(st) : undefined} />);
        return (<Fragment key={entry.id}>{index === 0 && suggestionRows(null, entry.start)}{stopRows(before)}{moving && entry.kind === "photos" ? <LandingBox gap={moving.gaps.find((g) => g.kind === "between" && g.runFirstPhotoID === entry.photoIDs[0])} moving={moving} /> : onGapNote && entry.kind === "photos" && <GapLine onText={() => onGapNote(entry.photoIDs[0])} onPlace={onPlaceStop?.add} photos={gapPhotos && { load: () => gapPhotos.load(gapEnds(entries, index)?.[0], entry.photoIDs[0]), add: gapPhotos.add }} onRoute={onGapRoute && gapEnds(entries, index) ? () => { const [a, b] = gapEnds(entries, index)!; onGapRoute(a, b); } : undefined} />}{renderEntry(entry, index)}{stopRows(stops)}{suggestionRows(entry.start, index === entries.length - 1 ? null : entries[index + 1].start)}</Fragment>);
      })}
      {moving && entries.length > 0 ? <LandingBox gap={moving.gaps.find((g) => g.kind === "between" && !g.runFirstPhotoID && g.place !== "start")} moving={moving} /> : onGapNote && entries.length > 0 && <GapLine onText={() => onGapNote()} onPlace={onPlaceStop?.add} photos={gapPhotos && { load: () => gapPhotos.load(lastPhotoOf(entries), undefined), add: gapPhotos.add }} />}
    </div>
  );
  function renderEntry(entry: ItineraryEntry, index: number) {
    {
        if (entry.kind === "note") {
          if (!notes) return <div key={entry.id} className="journal-note"><Markdown blocks={readBlocks(entry.text ?? "")} /></div>;
          return (
            <JournalNote key={entry.id} text={entry.text ?? ""} index={entry.index ?? 0} count={entry.count ?? 1} autofocus={entry.id === newNoteID}
              onSave={(text) => notes.save(entry.id, text)} onMove={(by) => notes.move(entry.id, by)} onRemove={() => notes.remove(entry.id)}
              onLeaveEmpty={() => notes.remove(entry.id)} onDone={() => notes.done?.(entry.id)} onAttach={notes.attach} />
          );
        }
        if (entry.kind === "hop" && entry.hop?.foldedInto) return null;
        if (entry.kind === "hop" && entry.hop) {
          return <HopRow key={entry.id} entry={entry} hop={entry.hop} places={hopPlaces(entries, index)} dark={dark} otherNames={otherNames} onNotFlight={onNotFlight}
            onEditEnd={onHopEnd ? (side) => { const around = side === "start" ? entries.slice(0, index).reverse() : entries.slice(index + 1); const group = around.find((e) => e.kind === "photos"); onHopEnd(entry, side, group?.photoIDs ?? [], group?.placeTitle); } : undefined}
            onJoin={onSplitMoves ? joinNextOf(entries, index, (a, b) => onSplitMoves(a, b, false)) : undefined}
            onSplit={onSplitMoves && entry.hop.run?.kind === "ride" && entry.hop.run.legs.length > 1 ? () => onSplitMoves(entry.hop!.run!.start, entry.hop!.run!.end, true) : undefined} onShow={onShowHop && (() => onShowHop(entry))}
            lit={litRow === entry.id} onRevert={onRevertHop && entry.hop.reverts ? () => onRevertHop(entry) : undefined}
            onDraw={onDrawHop && (entry.hop.routeID || entry.hop.movementID) ? () => onDrawHop(entry) : undefined}
            onErase={onEraseRoute && entry.hop.routeID ? () => onEraseRoute(entry) : undefined}
            onMode={onHopMode && entry.hop.movementID && entry.hop.kind !== "drawn" ? (mode, name) => onHopMode(entry, mode, name) : undefined} />;
        }
        const heading = entry.placeTitle && entry.placeID !== lastPlace ? entry.placeTitle : null;
        lastPlace = entry.placeID ?? lastPlace;
        return (
          <section key={entry.id} className={litRow === entry.id ? "itinerary-entry lit" : "itinerary-entry"} data-row={entry.id}>
            {heading && <PlaceHeading title={heading} onRestore={onPlaceStop ? (() => { const st = (placeStops ?? []).find((x) => x.time === entry.start); return st ? () => onPlaceStop.remove(st) : undefined; })() : undefined} onShow={onShowHop ? () => onShowHop(entry) : undefined} onTake={onSplitMoves ? takeIntoMoveOf(entries, index, (a, b) => onSplitMoves(a, b, false, true)) : undefined} onRename={onRenameBlock ? (name) => onRenameBlock(entry, name, (placeStops ?? []).find((st) => st.time === entry.start)?.id) : undefined} />}
            {entry.contextID && landmarks?.get(entry.contextID) && (() => {
              const v = landmarks.get(entry.contextID!)!;
              return (
                <div className={`landmark-visit${v.confirmed ? "" : " unconfirmed"}${v.quiet ? " quiet" : ""}`}>
                  <div className="callout">{v.shownTitle ?? v.title}{!v.confirmed && <span className="supporting"> · 추정</span>}</div>
                  {!v.confirmed && onLandmark && (
                    <div className="landmark-actions caption">
                      <button onClick={() => onLandmark(v, "confirmed")}>맞아요</button>
                      <button onClick={() => onLandmark(v, "rejected")}>여기가 아니에요</button>
                      {v.alternatives.map((a) => <button key={a.key} onClick={() => onLandmark(v, "chose", a.key)}>대신 {a.shownName ?? a.name}</button>)}
                    </div>
                  )}
                </div>
              );
            })()}
            <div className="itinerary-row">
              <span className="itinerary-time">{entry.localStart}</span>
              <Symbol name={entry.symbol} color={entry.kind === "photos" ? color : "var(--tint)"} />
              <div className="itinerary-content">
                {entry.kind === "timeZone"
                  ? <ZoneChange entry={entry} />
                  : <PhotoGroup entry={entry} photos={entry.photoIDs.map((id) => byID.get(id)).filter((p): p is DayPhoto => !!p)}
                      selectedPhotoID={selectedPhotoID} onSelect={onSelect} onOpen={onOpen}
                      zone={day.timeZoneID} onSetTime={onSetTime} timeEditRequest={timeEditRequest} onShowInfo={onShowInfo} onPlace={onPlace} onRemove={onRemovePhotos} onTray={onTray} onHide={onHide} onShowOnMap={onShowOnMap} onReturnDay={onReturnDay} onShiftGroup={onShiftGroup} picked={picked} dayPhotos={photos}
                      runOptions={runOptions} onRunOption={onRunOption} runRange={runRange}
                      followUps={followUps?.filter((q) => entry.photoIDs.includes(q.photoID))} onAnswer={onAnswer} signs={signs} onSign={onSign} moving={moving} onMove={onMove} />}
              </div>
            </div>
          </section>
        );
    }
  }
}

/** A place block's heading; right-click 이름 바꾸기 writes the name here, Return saves it. */
function PlaceHeading({ title, onRename, onTake, onShow, onRestore }: { onRestore?: () => void; title: string; onRename?(name: string): void; onTake?: () => void; onShow?: () => void }) {
  const [editing, setEditing] = useState(false);
  const [name, setName] = useState(title);
  if (editing) {
    return <input className="place-stop-name" autoFocus value={name} aria-label="장소 이름" onChange={(e) => setName(e.target.value)} onBlur={() => setEditing(false)}
      onKeyDown={(e) => { if (e.key === "Enter" && name.trim()) { onRename?.(name.trim()); setEditing(false); } if (e.key === "Escape") setEditing(false); }} />;
  }
  const interactive = !!(onShow || onRename);
  return <h3 className="place-heading" role={interactive ? "button" : undefined} tabIndex={interactive ? 0 : undefined}
    title={interactive ? `${title}${onShow ? " · 클릭: 지도에서 보기" : ""}${onRename ? " · 두 번 클릭 또는 Return: 이름 바꾸기" : ""}${onRestore ? " · Ctrl+Backspace: 사진의 장소 이름으로 되돌리기" : ""}` : undefined}
    onClick={onShow}
    onDoubleClick={onRename ? () => { setName(title); setEditing(true); } : undefined}
    onKeyDown={interactive ? (e) => {
      if (e.key === "Enter" && onRename) { e.preventDefault(); setName(title); setEditing(true); }
      else if ((e.key === "Backspace" || e.key === "Delete") && (e.ctrlKey || e.metaKey) && onRestore) { e.preventDefault(); onRestore(); }
    } : undefined}
    onContextMenu={onRename || onTake || onShow || onRestore ? (e) => { e.preventDefault(); setName(title); showMenu(e.clientX, e.clientY, [...(onShow ? [{ title: "지도에서 보기", run: onShow }] : []), ...(onRename ? [{ title: "이름 바꾸기", run: () => setEditing(true) }] : []), ...(onRestore ? [{ title: "사진의 장소 이름으로 되돌리기", run: onRestore }] : []), ...(onTake ? [{ title: "이 사진들을 이동에 넣기", run: onTake }] : [])]); } : undefined}>{title}</h3>;
}

/** 공항·명소 제안 행: shown as a suggestion until 일정에 추가 or ×. */
function SuggestionRow({ item, onShow, onAccept, onDismiss }: { item: Suggestion; onShow?(): void; onAccept?(): void; onDismiss?(): void }) {
  return (
    <section className="itinerary-entry suggestion" data-row={item.id} onDoubleClick={onShow} title={onShow ? "두 번 클릭해 지도에서 봅니다" : undefined}>
      <div className="itinerary-row">
        <span className="itinerary-time">{item.localTime}</span>
        <Symbol name={item.kind === "airport" ? "airplane" : "mappin"} color="var(--supporting)" />
        <div className="itinerary-content">
          <div className="callout supporting">{item.title}<span className="caption"> · {item.kind === "airport" ? "공항 제안" : "명소 제안"}</span></div>
          <div className="suggestion-actions caption">
            {onAccept && <button onClick={onAccept}>＋ 일정에 추가</button>}
            {onDismiss && <button onClick={onDismiss} aria-label={`${item.title} 제안 지우기`}>×</button>}
          </div>
        </div>
      </div>
    </section>
  );
}

/** 사진 없는 장소 (RecallPlaceStopRow): a named place with a time, "≈" when the time is a guess. */
function PlaceStopRow({ stop, onRename, onRemove, onMoveTo }: { stop: PlaceStop; onRename?(name: string): void; onRemove?(): void; onMoveTo?(): void }) {
  const [editing, setEditing] = useState(false);
  const [name, setName] = useState(stop.name);
  return (
    <section className="itinerary-entry place-stop" data-row={stop.id}
      onContextMenu={(e) => {
        e.preventDefault();
        showMenu(e.clientX, e.clientY, [
          ...(onRename ? [{ title: "이름 바꾸기", run: () => { setName(stop.name); setEditing(true); } }] : []),
          ...(onMoveTo ? [{ title: "지도에서 위치 옮기기", run: onMoveTo }] : []),
          ...(onRemove ? [{ title: "", divider: true, run() {} }, { title: "일정에서 빼기", run: onRemove }] : []),
        ]);
      }}>
      <div className="itinerary-row">
        <span className="itinerary-time">{stop.localTime}</span>
        <Symbol name={stop.symbol ?? "mappin"} color="var(--tint)" />
        <div className="itinerary-content">
          {editing
            ? <input className="place-stop-name" autoFocus value={name} onChange={(e) => setName(e.target.value)} aria-label="장소 이름"
                onBlur={() => setEditing(false)}
                onKeyDown={(e) => { if (e.key === "Enter" && name.trim()) { onRename?.(name.trim()); setEditing(false); } if (e.key === "Escape") setEditing(false); }} />
            : <div className="callout">{stop.title}</div>}
        </div>
      </div>
    </section>
  );
}

const weekdayLong = new Intl.DateTimeFormat(locale, { weekday: "long", timeZone: "UTC" });

/** "3일차  2025년 11월 4일 화요일  09:12–18:40 · 사진 24장" (RecallDayHeader). */
function DayHeader({ day, photos, options }: { day: DaySummary; photos: DayPhoto[]; options?: { realign(): void; restorePoints(): Promise<{ revisionID: string; title: string }[]>; restore(revisionID: string): void } }) {
  const [y, m, d] = day.date.split("-").map(Number);
  const weekdayName = weekdayLong.format(new Date(Date.UTC(y, m - 1, d)));
  const date = isEnglish ? `${weekdayName}, ${new Date(Date.UTC(y, m - 1, d)).toLocaleDateString("en-US", { month: "short", day: "numeric", year: "numeric", timeZone: "UTC" })}` : `${y}년 ${m}월 ${d}일 ${weekdayName}`;
  const timed = photos.filter((p) => p.localTime);
  const first = timed[0]?.localTime, last = timed[timed.length - 1]?.localTime;
  const span = first && last ? (first === last ? first : `${first}–${last}`) : null;
  return (
    <header className="day-header">
      <span className="day-header-number">{day.number}일차</span>
      <span className="day-header-date">{date}</span>
      {options && (
        <button type="button" className="day-options" aria-label="이날 기록 옵션" title="이날 기록 옵션" aria-haspopup="menu"
          onClick={async (e) => {
            const box = e.currentTarget.getBoundingClientRect();
            const points = await options.restorePoints().catch(() => []);
            showMenu(box.left, box.bottom + 2, [
              { title: "사진 묶음 처음대로 되돌리기 (글은 남김)", run: options.realign },
              ...(points.length ? [{ title: "", divider: true, run() {} }, { title: "원래대로 복원", disabled: true, run() {} }, ...points.map((p) => ({ title: p.title, run: () => options.restore(p.revisionID) }))] : []),
            ]);
          }}>⋯</button>
      )}
      {photos.length > 0 && <span className="day-header-summary">{[span, `사진 ${grouped(photos.length)}장`].filter(Boolean).join(" · ")}</span>}
    </header>
  );
}

function ZoneChange({ entry }: { entry: ItineraryEntry }) {
  const city = (zone?: string) => zone?.split("/").pop()?.replace(/_/g, " ") ?? "";
  return (
    <div className="zone-change" title={`${entry.fromTimeZoneID} → ${entry.toTimeZoneID} · 새 시간대 첫 위치 기록 시각 · 경계 통과 시각 미확인`}>
      <div className="callout">시간대 이동 · {city(entry.fromTimeZoneID)} → {city(entry.toTimeZoneID)}</div>
      <div className="caption supporting">{entry.localStart}</div>
    </div>
  );
}

/** RecallPhotoGallery in its "큰 사진 + 목록" layout: the chosen photo large, the group's strip under it. */
function PhotoGroup({ signs, onSign, onShiftGroup, picked, dayPhotos, entry, photos, selectedPhotoID, onSelect, onOpen, zone, onSetTime, timeEditRequest, onShowInfo, onShowOnMap, onReturnDay, onPlace, onRemove, onTray, onHide, runOptions, onRunOption, runRange, followUps, onAnswer, moving, onMove }: {
  moving?: { gaps: LandingGap[]; active: string | null; hover(id: string | null): void; land(gap: LandingGap): void; cancel(): void }; onMove?(photos: DayPhoto[]): void;
  onShowOnMap?(photo: DayPhoto): void;
  onReturnDay?(photos: DayPhoto[]): void;
  picked?: Set<string>; dayPhotos?: DayPhoto[];
  /** 시간 바꾸기 for the whole group: every photo moves by the same amount (photo.shiftTimes). */
  onShiftGroup?(photos: DayPhoto[], seconds: number): void;
  entry: ItineraryEntry; photos: DayPhoto[]; selectedPhotoID: string | null;
  onSelect(id: string, extend?: boolean, toggle?: boolean): void; onOpen(photo: DayPhoto): void;
  runOptions?(photo: DayPhoto): Promise<RunOption[]>; onRunOption?(option: RunOption): void;
  runRange?: Set<string> | null; followUps?: FollowUp[]; onAnswer?(followUp: FollowUp, accept: boolean): void;
  signs?: SignSuggestion[]; onSign?: { accept(photoID: string, wholeBlock?: boolean): void; dismiss(photoID: string): void };
  zone: string; onSetTime?(photo: DayPhoto, clock: string): void;
  timeEditRequest?: { photoID: string; token: number } | null; onShowInfo?(photo: DayPhoto): void; onPlace?(photo: DayPhoto, acting?: DayPhoto[]): void;
  onRemove?(photos: DayPhoto[]): void;
  onTray?(photos: DayPhoto[], held: boolean): void;
  onHide?(photos: DayPhoto[], hidden: boolean): void;
}) {
  // 시간 바꾸기: the shown photo's time typed over in place (InlineTimeText).
  const [timeEditing, setTimeEditing] = useState<string | null>(null);
  useEffect(() => {
    if (timeEditRequest && photos.some((p) => p.photoID === timeEditRequest.photoID)) setTimeEditing(timeEditRequest.photoID);
  }, [timeEditRequest?.token]);
  const [expanded, setExpanded] = useState(false);
  const [groupTime, setGroupTime] = useState<string | null>(null);
  const [shownID, setShownID] = useState<string | null>(null);
  const box = useRef<HTMLDivElement>(null);
  const holdsSelection = photos.some((p) => p.photoID === selectedPhotoID);
  useEffect(() => { if (holdsSelection) { setShownID(selectedPhotoID); box.current?.scrollIntoView({ block: "nearest" }); } }, [holdsSelection, selectedPhotoID]);
  const index = Math.max(0, photos.findIndex((p) => p.photoID === shownID));
  const shown = photos[index];
  if (!shown) return null;
  const span = entry.localStart === entry.localEnd ? entry.localStart : `${entry.localStart}–${entry.localEnd}`;
  const choose = (id: string, extend?: boolean, toggle?: boolean) => { setShownID(id); onSelect(id, extend, toggle); };
  const move = (delta: number) => {
    const next = photos[index + delta];
    if (next) choose(next.photoID);
  };
  const openOptions = async (x: number, y: number) => {
    choose(shown.photoID);
    const runs = runOptions && onRunOption ? await runOptions(shown) : [];
    // What places, moves or removes a picked photo acts on every picked one; while a new block's photos are chosen the photo acts alone.
    const acting = picked?.has(shown.photoID) && !runRange ? (dayPhotos ?? photos).filter((p) => picked.has(p.photoID)) : [shown];
    const many = acting.length > 1, pre = many ? `사진 ${acting.length}장 ` : "";
    showMenu(x, y, [
            { title: "크게 보기 · Space", run: () => onOpen(shown) },
            ...(onShowOnMap ? [{ title: "지도에서 보기", run: () => onShowOnMap(shown) }] : []),
            ...(onShowInfo ? [{ title: "사진 정보", run: () => onShowInfo(shown) }] : []),
            ...(onSetTime || onReturnDay ? [{ title: "", divider: true, run() {} }] : []),
            ...(onReturnDay && shown.placedElsewhere ? [{ title: many ? `사진 ${acting.filter((p) => p.placedElsewhere).length}장 원래 날로 되돌리기` : "원래 날로 되돌리기", run: () => onReturnDay(acting.filter((p) => p.placedElsewhere)) }] : []),
            ...(onSetTime ? [{ title: "시간 바꾸기", disabled: shown.placedElsewhere || !shown.time, run: () => setTimeEditing(shown.photoID) }] : []),
            ...(onPlace ? [{ title: `${pre}지도에서 위치 옮기기`, run: () => onPlace(shown, acting) }] : []),
            ...(onMove ? [{ title: `${pre}일정에서 옮기기`, run: () => onMove(acting) }] : []),
            ...(runs.length > 0 ? [{ title: "", divider: true, run() {} }, ...runs.map((o) => ({ title: o.title, run: () => onRunOption!(o) }))] : []),
            ...(onTray ? [{ title: "", divider: true, run() {} }, shown.held
              ? { title: "그대로 되돌리기", run: () => onTray(acting, false) }
              : { title: `${pre}임시 보관함에 넣기`, run: () => onTray(acting, true) }] : []),
            ...(onHide ? [shown.hidden
              ? { title: "숨김 풀기", run: () => onHide(acting, false) }
              : { title: many ? `${pre}숨기기` : "사진 숨기기", run: () => onHide(acting, true) }] : []),
            ...(onRemove ? [{ title: "", divider: true, run() {} }, { title: `${pre}여행에서 빼기`, run: () => onRemove(acting) },
              ...(photos.length > 1 ? [{ title: `이 묶음 ${photos.length}장 모두 여행에서 빼기`, run: () => onRemove(photos) }] : [])] : []),
          ]);
  };
  return (
    <div className="photo-group" ref={box}>
      <div className="photo-group-head">
        <div>
          {onShiftGroup && !photos.some((p) => p.placedElsewhere) ? (groupTime
            ? <input className="group-time-input" autoFocus value={groupTime} aria-label="묶음 시간" placeholder="HH:mm" style={{ width: 70 }}
                onChange={(e) => setGroupTime(e.target.value)} onBlur={() => setGroupTime(null)}
                onKeyDown={(e) => {
                  if (e.key === "Escape") { setGroupTime(null); return; }
                  if (e.key !== "Enter") return;
                  const m = /^(\d{1,2}):(\d{2})$/.exec(groupTime.trim()); const s0 = /^(\d{1,2}):(\d{2})/.exec(entry.localStart);
                  setGroupTime(null);
                  if (!m || !s0) return;
                  const seconds = ((+m[1] * 60 + +m[2]) - (+s0[1] * 60 + +s0[2])) * 60;
                  if (seconds !== 0) onShiftGroup(photos, seconds);
                }} />
            : <button type="button" className="headline group-time" title={photos.length > 1 ? `클릭해 이 묶음 ${photos.length}장의 시간을 함께 바꾸기` : "클릭해 시간 바꾸기"} onClick={() => setGroupTime(entry.localStart.slice(0, 5))}>{span}</button>)
            : <div className="headline">{span}</div>}
          <div className="caption supporting">사진 {grouped(photos.length)}장</div>
        </div>
        <span className="caption supporting tabular">{index + 1} / {photos.length}</span>
        {photos.length > 1 && (
          <button className="link-button caption" onClick={() => setExpanded(!expanded)} aria-label={expanded ? "사진 전체 접기" : "사진 전체 펼치기"}>
            {expanded ? "접기" : <><span aria-hidden="true">⊞ </span>전체 펼치기</>}
          </button>
        )}
      </div>
      <button className={`large-photo${picked?.has(shown.photoID) ? " picked" : ""}${shown.held || shown.hidden ? " held" : ""} ${holdsSelection && shown.photoID === selectedPhotoID ? "selected" : ""}${runRange?.has(shown.photoID) ? " in-new-run" : ""}`}
        onClick={(e) => choose(shown.photoID, e.shiftKey, e.ctrlKey || e.metaKey)} onDoubleClick={() => onOpen(shown)}
        onContextMenu={(e) => { e.preventDefault(); void openOptions(e.clientX, e.clientY); }}
        // Dragging is moving (일정에서 옮기기): the gaps open their landing boxes and a drop on one lands the photo.
        draggable={!!onMove && !shown.held}
        onDragStart={(e) => { if (!picked?.has(shown.photoID)) choose(shown.photoID); e.dataTransfer.setData("text/plain", shown.photoID); e.dataTransfer.setData("application/x-trailback-photo", shown.photoID); e.dataTransfer.effectAllowed = "move"; setTimeout(() => onMove?.(picked?.has(shown.photoID) && picked.size > 1 && !runRange ? (dayPhotos ?? photos).filter((p) => picked.has(p.photoID)) : [shown]), 0); }}
        onDragEnd={(e) => { if (e.dataTransfer.dropEffect === "none") moving?.cancel(); }}
        onKeyDown={(e) => {
          if (e.key === " ") { onOpen(shown); e.preventDefault(); }
          if (e.key === "ArrowLeft") { move(-1); e.preventDefault(); }
          if (e.key === "ArrowRight") { move(1); e.preventDefault(); }
        }}
        aria-label={[shown.localTime, shown.filename].filter(Boolean).join(" · ")}>
        <Thumb photoID={shown.photoID} fallback={shown.thumbPath} loading="lazy" />
        {picked?.has(shown.photoID) && <span className="picked-mark large" role="img" aria-label="고른 사진">✓</span>}
      </button>
      <button type="button" className="link-button caption photo-options" aria-haspopup="menu" onClick={(e) => { const r = e.currentTarget.getBoundingClientRect(); void openOptions(r.left, r.bottom + 4); }}>사진 옵션 ▾</button>
      <div className="photo-line caption supporting tabular">
        {shown.localTime && (onSetTime && shown.time ? (
          timeEditing === shown.photoID ? (
            <input type="text" inputMode="numeric" pattern="[0-9]{2}:[0-9]{2}(:[0-9]{2})?" className="inline-time" autoFocus aria-label="바꿀 촬영 시각 (시:분:초)"
              defaultValue={zonedParts(shown.time, zone)[1]} onFocus={(e) => e.currentTarget.select()}
              onKeyDown={(e) => {
                if (e.key === "Escape") { e.preventDefault(); setTimeEditing(null); }
                if (e.key === "Enter") {
                  e.preventDefault();
                  const typed = e.currentTarget.value, before = zonedParts(shown.time!, zone)[1];
                  setTimeEditing(null);
                  if (/^\d{1,2}:\d{2}(:\d{2})?$/.test(typed) && typed.padStart(typed.length === 4 || typed.length === 7 ? typed.length + 1 : typed.length, "0").padEnd(8, ":00") !== before) onSetTime(shown, (/^\d:/.test(typed) ? `0${typed}` : typed).replace(/^(\d{2}:\d{2})$/, "$1:00"));
                }
              }}
              onBlur={() => setTimeEditing(null)} />
          ) : (
            <button type="button" className="inline-time-text" title="클릭해 이 사진의 시간 바꾸기" onClick={() => setTimeEditing(shown.photoID)}>{shown.localTime}</button>
          )
        ) : shown.localTime)}
        {[shown.localTime ? "" : null, shown.filename].filter((x) => x !== null).join(" · ")}
        {shown.placement === "estimated" && " · 앞뒤 사진으로 정한 위치"}</div>
      {entry.evidence && (
        <div className="photo-evidence caption supporting" title={entry.evidence.reviewNote}>
          {entry.evidence.headline ?? `${entry.evidence.source} 단서 · 장소·동선 확정 아님${entry.evidence.missingGPS ? " · 사진에 위치 없음" : ""}`}
          {entry.evidence.sourcePath && <> <button type="button" className="link-button" onClick={() => { void platform.reveal(entry.evidence!.sourcePath!).catch(() => undefined); }}>이 위치 자료 보기</button></>}
          {entry.evidence.details && entry.evidence.details.length > 0 && (
            <details className="map-place-visit-evidence"><summary>묶은 근거</summary>
              {entry.evidence.details.map((line, i) => <p key={i} className="caption supporting">{line}</p>)}
            </details>
          )}
        </div>
      )}
      {photos.length > 1 && (
        <div className={expanded ? "photo-group-grid" : "photo-strip"}>
          {photos.map((p) => (<Fragment key={p.photoID}>
            {moving?.gaps.filter((g) => g.kind === "inner" && g.afterPhotoID === p.photoID).map((g) => <LandingBox key={g.id} gap={g} moving={moving} inner />)}
            <button className={`strip-cell ${p.photoID === shown.photoID ? "current" : ""}${picked?.has(p.photoID) ? " picked" : ""}${runRange?.has(p.photoID) ? " in-new-run" : ""}`}
              onClick={(e) => choose(p.photoID, e.shiftKey, e.ctrlKey || e.metaKey)} onDoubleClick={() => onOpen(p)} title={p.localTime} aria-label={[p.filename, p.localTime].filter(Boolean).join(", ") || undefined}>
              <Thumb photoID={p.photoID} fallback={p.thumbPath} loading="lazy" />
              {picked?.has(p.photoID) && <span className="picked-mark" role="img" aria-label="고른 사진">✓</span>}
            </button></Fragment>
          ))}
        </div>
      )}
      {(() => {
        const sign = signs?.find((x) => x.photoID === shown.photoID);
        if (!sign) return null;
        const block = sign.lodging && (sign.blockPhotoIDs?.length ?? 0) > 1;
        return (
          <div className="sign-suggestion caption" role="group" aria-label={`간판 글자로 추정: ${sign.label}`} title={sign.reason}>
            <div><strong>{`‘${sign.name}’에서 찍었나요?`}</strong><span className="supporting"> · {sign.label}</span></div>
            <div className="sign-actions">
              {onSign && <button type="button" onClick={() => onSign.accept(shown.photoID)}>이 장소 쓰기</button>}
              {onSign && block && <button type="button" onClick={() => onSign.accept(shown.photoID, true)}>{`모두 추가 (${sign.blockPhotoIDs!.length})`}</button>}
              {onSign && <button type="button" onClick={() => onSign.dismiss(shown.photoID)} aria-label="간판 글자 제안 지우기">×</button>}
            </div>
          </div>
        );
      })()}
      {followUps?.map((q) => (
        <div key={q.id} className="follow-up" role="group" aria-label={q.question}>
          <span className="caption">{q.question}</span>
          <span className="spacer" />
          <button type="button" className={q.recommendsAccept ? "" : "prominent"} autoFocus={!q.recommendsAccept} onClick={() => onAnswer?.(q, false)}>{q.declineTitle}</button>
          <button type="button" className={q.recommendsAccept ? "prominent" : ""} autoFocus={q.recommendsAccept} onClick={() => onAnswer?.(q, true)}>{q.acceptTitle}</button>
        </div>
      ))}
    </div>
  );
}

/** The Mac's SF Symbols for an entry, drawn as small line icons. */
function Symbol({ name, color }: { name: string; color: string }) {
  const paths: Record<string, string> = {
    photo: "M4 6h16v12H4z M7 15l3-3 2 2 3-3 3 4 M9 9.5a1 1 0 1 0 0 .1",
    "photo.stack": "M6 8h14v11H6z M4 5h14v1.5 M9 16l3-3 2 2 2-2 2 3",
    airplane: "M3 13l7-1 4-7h2l-2 7 5 1v2l-5-1-2 6h-2l1-6-8-1z",
    globe: "M12 3a9 9 0 1 0 .1 0 M3 12h18 M12 3c3 3 3 15 0 18 M12 3c-3 3-3 15 0 18",
  };
  return (
    <svg className="itinerary-symbol" width="22" height="22" viewBox="0 0 24 24" aria-hidden="true">
      <path d={paths[name] ?? paths.photo} fill="none" stroke={color} strokeWidth="1.6" strokeLinejoin="round" strokeLinecap="round" />
    </svg>
  );
}

/** The places a hop leaves and reaches, from the rows around it, until the core names them. */
function hopPlaces(entries: ItineraryEntry[], index: number) {
  const hop = entries[index].hop!;
  const from = hop.fromRow ? entries.find((e) => e.id === hop.fromRow)?.placeTitle : undefined;
  // The row the move leads to: memos may stand between (they carry no place).
  const to = entries.slice(index + 1).find((e) => e.kind === "photos" || e.kind === "timeZone")?.placeTitle;
  return { from, to };
}

/** RecallHopPlaces.text: "강변 → 중앙역", "강변 안에서", 장소 미확인. */
function placesText(from?: string, to?: string) {
  const f = from?.trim() || undefined, t = to?.trim() || undefined;
  if (f && f === t) return `${f} 안에서`;
  return `${f ?? "장소 미확인"} → ${t ?? "장소 미확인"}`;
}

/** RecallStageText.distance: "850 m", "4.2 km", "23 km". */
export function distanceText(meters?: number) {
  if (meters === undefined || !Number.isFinite(meters) || meters < 0) return "거리 미확인";
  if (meters < 1000) return `${Math.round(meters)} m`;
  return meters < 10_000 ? `${(meters / 1000).toFixed(1)} km` : `${Math.round(meters / 1000)} km`;
}

const MODE_TITLE: Record<string, string> = { road: "차량", walking: "도보", cycling: "자전거", rail: "기차", flight: "비행기", ferry: isEnglish ? "Ferry" : "배", unknown: "모름" };
/** RecallUnknownHopText.choices with their raw values (hop.setMode), words (HopInfo.mode) and titles. */
const HOP_CHOICES: [HopModeRaw, string, string][] = [
  ["Walking", "walking", "걷기"], ["Road vehicle", "road", "차량"], ["Cycling", "cycling", "자전거"],
  ["Rail / transit", "rail", "기차·지하철"], ["Flight", "flight", "비행기"], ["Ferry", "ferry", isEnglish ? "Ferry" : "배"],
];
const LOOK_TITLE = { observed: "확인됨", inferred: "추정", unknown: "미확인" } as const;
/** RecallStageText.color: the system colours, light and dark. */
const MODE_COLOR: Record<string, [string, string]> = {
  road: ["#007aff", "#0a84ff"], walking: ["#ff9500", "#ff9f0a"], cycling: ["#34c759", "#30d158"], rail: ["#af52de", "#bf5af2"],
  flight: ["#30b0c7", "#40c8e0"], ferry: ["#32ade6", "#64d2ff"],
};

/**
 * RecallHopRow: the move's mode icon with the map's line for it, then when, between which places and
 * how far. Changing the mode comes with the core's hop methods.
 */
function HopRow({ entry, hop, places, dark, otherNames, onEditEnd, onNotFlight, onSplit, onJoin, onShow, lit, onMode, onRevert, onDraw, onErase }: { entry: ItineraryEntry; hop: HopInfo; places: { from?: string; to?: string }; dark: boolean; otherNames?: string[]; onNotFlight?(): void; onSplit?(): void; onJoin?(): void;
  onEditEnd?(side: "start" | "end"): void;
  onShow?(): void; lit?: boolean; onMode?(mode?: HopModeRaw, name?: string): void; onRevert?(): void; onDraw?(): void; onErase?(): void }) {
  // 기타…: the name is written here, in the row; Return saves it, Escape leaves the row as it was.
  const [naming, setNaming] = useState(false);
  const mode = hop.shownMode ?? hop.chosen ?? hop.mode ?? "unknown";
  const look = hop.shownLook ?? hop.look ?? "unknown";
  const unknownMark = mode === "unknown" && !hop.other;
  const times = hop.times ?? (entry.localStart === entry.localEnd ? entry.localStart : `${entry.localStart} → ${entry.localEnd}`);
  let route = hop.route ?? placesText(places.from, places.to);
  if (!hop.route && mode === "flight" && route === "장소 미확인 → 장소 미확인") route = "비행";
  const distance = hop.distance ?? (hop.other ? `${hop.other} · ${distanceText(hop.meters)}` : distanceText(hop.meters));
  const caption = hop.caption ?? [times, route, distance].filter(Boolean).join(" · ");
  const said = unknownMark
    ? (hop.unknownReason ? `이동 수단 미확인 · ${hop.unknownReason}` : "이동 수단 미확인")
    : `이 구간의 이동 수단 · ${hop.other ? `기타 · ${hop.other}` : hop.modeTitle ?? MODE_TITLE[mode] ?? mode}${hop.chosen ? " · 직접 저장함" : ""} · 지도에 ${LOOK_TITLE[look]} 선`;
  const color = unknownMark ? "var(--supporting)" : (MODE_COLOR[mode]?.[dark ? 1 : 0] ?? "var(--supporting)");
  // The hop's one menu (RecallHopRow.moveItems): the modes, 기타 and its name, 모름으로 두기. A choice
  // checked again is still a choice: it finds its road once more.
  const hasMenu = !!onMode || (hop.kind === "drawn" && !!(onDraw || onErase));
  const menuTimer = useRef(0);
  const openModeMenu = (x: number, y: number) => {
    // A route the owner drew where the app found no move: only 경로 그리기 (open it again) and 경로 지우기.
    if (hop.kind === "drawn") {
      const items = [...(onDraw ? [{ title: "경로 그리기", run: onDraw }] : []), ...(onErase ? [{ title: "경로 지우기", run: onErase }] : [])];
      if (items.length) showMenu(x, y, items);
      return;
    }
    if (!onMode) return;
    const saved = hop.chosen;
    showMenu(x, y, [
      ...HOP_CHOICES.map(([raw, word, title]) => ({ title, checked: !hop.other && saved === word, run: () => onMode(raw) })),
      ...Array.from(new Set([...(hop.other ? [hop.other] : []), ...(otherNames ?? [])])).map((n) => ({ title: n, checked: n === hop.other, run: () => onMode("Unknown", n) })),
      { title: "기타…", run: () => setNaming(true) },
      { title: "모름으로 두기", disabled: !saved && !hop.other, run: () => onMode(undefined) },
      ...(onJoin ? [{ title: "다음 이동과 합치기", run: onJoin }] : []),
      ...(onSplit ? [{ title: "이동 나누기", run: onSplit }] : []),
      ...(onDraw || onRevert ? [{ title: "", divider: true, run() {} }] : []),
      ...(onDraw ? [{ title: "경로 그리기", run: onDraw }] : []),
      ...(onRevert ? [{ title: "자동 경로로 되돌리기", run: onRevert }] : []),
      ...(onEditEnd ? [{ title: "", divider: true, run() {} }, { title: "출발 위치 바꾸기", run: () => onEditEnd("start") }, { title: "도착 위치 바꾸기", run: () => onEditEnd("end") }] : []),
    ]);
  };
  return (
    <div className={lit ? "hop-row lit" : "hop-row"} data-row={entry.id} role="group" aria-label={`이동 구간 · ${route}`}
      onContextMenu={hasMenu ? (e) => { e.preventDefault(); openModeMenu(e.clientX, e.clientY); } : undefined}>
      {hasMenu ? (
        <span className="hop-mode">
          <button type="button" className="hop-mode-button" title={hop.kind === "drawn" ? `${said} · 클릭해 경로를 고치거나 지웁니다` : `${said} · 클릭해 이동 수단을 바꾸거나 경로를 그립니다`}
            aria-label={`이동 수단 · ${unknownMark ? "이동 수단 미확인" : hop.other ?? hop.modeTitle ?? MODE_TITLE[mode] ?? mode}`} aria-haspopup="menu"
            onMouseDown={(e) => e.stopPropagation()}
            onClick={(e) => {
              // As on the Mac, a single click waits out a possible second one: two clicks show the line instead of choosing.
              const box = e.currentTarget.getBoundingClientRect();
              if (menuTimer.current) { window.clearTimeout(menuTimer.current); menuTimer.current = 0; }
              if (e.detail >= 2 && onShow) { onShow(); return; }
              // From the keyboard (detail 0) there is no second click to wait for.
              if (!onShow || e.detail === 0) { openModeMenu(box.left, box.bottom + 2); return; }
              menuTimer.current = window.setTimeout(() => { menuTimer.current = 0; openModeMenu(box.left, box.bottom + 2); }, 260);
            }}>
            <ModeIcon mode={unknownMark ? "question" : hop.other ? "other" : mode} color={color} faint={!unknownMark && look === "unknown"} />
            <svg width="7" height="5" viewBox="0 0 7 5" aria-hidden="true" className="hop-chevron"><path d="M0.8 1l2.7 2.6L6.2 1" fill="none" stroke="currentColor" strokeWidth="1.3" strokeLinecap="round" strokeLinejoin="round" /></svg>
          </button>
          <LineSwatch look={look} />
        </span>
      ) : (
        <span className="hop-mode" title={said}>
          <ModeIcon mode={unknownMark ? "question" : hop.other ? "other" : mode} color={color} faint={!unknownMark && look === "unknown"} />
          <LineSwatch look={look} />
        </span>
      )}
      {naming && onMode ? (
        <span className="hop-caption tabular">
          <span className="hop-fixed">{times} · </span>
          <input className="hop-other-field" autoFocus aria-label="이동 수단 이름" placeholder="케이블카, 곤돌라…" defaultValue={hop.other ?? ""}
            onKeyDown={(e) => {
              if (e.key === "Escape") { e.preventDefault(); setNaming(false); }
              if (e.key === "Enter") { e.preventDefault(); const name = e.currentTarget.value.trim(); setNaming(false); if (name) onMode("Unknown", name); }
            }}
            onBlur={() => setNaming(false)} />
        </span>
      ) : <>
      {/* One click shows the hop's line on the map, lit until another is chosen; Return does the same. */}
      <span className="hop-caption tabular" title={onShow ? `${caption} · 클릭: 지도에서 보기` : caption}
        role={onShow ? "button" : undefined} tabIndex={onShow ? 0 : undefined} aria-description={onShow ? "지도에서 보기" : undefined}
        onClick={onShow} onKeyDown={onShow && ((e) => { if (e.key === "Enter") { e.preventDefault(); onShow(); } })}
        onMouseDown={(e) => { if (onShow) e.preventDefault(); }}>
        <span className="hop-fixed">{times} · </span>
        <span className="hop-route">{route}</span>
        <span className="hop-fixed">{distance ? ` · ${distance}` : ""}</span>
      </span>
      {onNotFlight && mode === "flight" && !hop.chosen && hop.kind !== "drawn" && (
        <button type="button" className="link-button caption" onClick={onNotFlight}
          title="탑승권에서 읽은 이 비행을 지도와 일정에서 거둡니다. 이날은 비행 없음으로 저장되고, Ctrl+Z로 되돌립니다.">비행이 아니에요</button>
      )}
      </>}
    </div>
  );
}

/** 다음 이동과 합치기: this line and the next one on the ground, with only photos between them; the core refuses what the analysis does not allow. */
function joinNextOf(entries: ItineraryEntry[], index: number, join: (start: string, end: string) => void): (() => void) | undefined {
  const here = entries[index];
  const ground = (h?: HopInfo) => !!h && h.kind !== "drawn" && !h.foldedInto && h.run?.kind !== "flights" && (h.shownMode ?? h.chosen ?? h.mode) !== "flight" && !h.stays;
  if (!ground(here.hop)) return undefined;
  for (let i = index + 1; i < entries.length; i++) {
    const next = entries[i];
    if (next.kind === "photos") continue;
    if (next.kind !== "hop" || !ground(next.hop)) return undefined;
    return () => join(here.hop?.run?.start ?? here.start, next.hop?.run?.end ?? next.end);
  }
  return undefined;
}

/** 이 사진들을 이동에 넣기 on a place block: the ground move right before or after it takes the block's photos (the nearer in time; the later on a tie). */
function takeIntoMoveOf(entries: ItineraryEntry[], index: number, join: (start: string, end: string) => void): (() => void) | undefined {
  const here = entries[index];
  const ground = (e?: ItineraryEntry) => !!e && e.kind === "hop" && !!e.hop && e.hop.kind !== "drawn" && !e.hop.foldedInto && e.hop.run?.kind !== "flights" && (e.hop.shownMode ?? e.hop.chosen ?? e.hop.mode) !== "flight";
  const before = ground(entries[index - 1]) ? entries[index - 1] : undefined;
  const after = ground(entries[index + 1]) ? entries[index + 1] : undefined;
  const gapBefore = before ? Date.parse(here.start) - Date.parse(before.hop?.run?.end ?? before.end) : Infinity;
  const gapAfter = after ? Date.parse(after.hop?.run?.start ?? after.start) - Date.parse(here.end) : Infinity;
  const move = after && gapAfter <= gapBefore ? after : before;
  if (!move) return undefined;
  const a = move.hop?.run?.start ?? move.start, b = move.hop?.run?.end ?? move.end;
  return () => join(a < here.start ? a : here.start, b > here.end ? b : here.end);
}

/** look.swatch: a short piece of the map's line, solid, dashed or faint. */
function LineSwatch({ look }: { look: "observed" | "inferred" | "unknown" }) {
  const dash = look === "inferred" ? "3 3.5" : look === "unknown" ? "1 7" : undefined;
  return (
    <svg width="14" height="6" viewBox="0 0 14 6" aria-hidden="true" className="hop-swatch">
      <line x1="0.5" y1="3" x2="13.5" y2="3" stroke="currentColor" strokeWidth={look === "unknown" ? 1.6 : 2} strokeDasharray={dash}
        strokeLinecap={look === "unknown" ? "round" : "butt"} opacity={look === "unknown" ? 0.6 : 1} />
    </svg>
  );
}

function ModeIcon({ mode, color, faint }: { mode: string; color: string; faint?: boolean }) {
  const paths: Record<string, string> = {
    road: "M5 15l1.5-5h11l1.5 5v3h-2v-1.5h-10V18H5z M5 15h14 M8 13h.01 M16 13h.01",
    walking: "M13 4.5a1.5 1.5 0 1 0 .1 0 M10 21l2-6 2 2v4 M12 15l-1-5 3-1 2 4 2 1 M11 10l-3 2v3",
    cycling: "M6 17a3 3 0 1 0 .1 0 M18 17a3 3 0 1 0 .1 0 M6 17l3-6h6l3 6 M9 11l3 6 3-6 M13 8h2",
    rail: "M7 4h10a2 2 0 0 1 2 2v9a2 2 0 0 1-2 2H7a2 2 0 0 1-2-2V6a2 2 0 0 1 2-2z M5 11h14 M8 20l2-3 M16 20l-2-3 M8.5 14h.01 M15.5 14h.01",
    flight: "M3 13l7-1 4-7h2l-2 7 5 1v2l-5-1-2 6h-2l1-6-8-1z",
    ferry: "M4 15l2 4h12l2-4z M7 15V9h10v6 M10 9V6h4v3 M3 21c2 0 2-1 4.5-1s2.5 1 4.5 1 2-1 4.5-1 2.5 1 4.5 1",
    other: "M12 3a9 9 0 1 0 .1 0 M8 12h.01 M12 12h.01 M16 12h.01",
    question: "M12 3a9 9 0 1 0 .1 0 M9.5 9.5a2.5 2.5 0 1 1 3.5 2.3c-.7.3-1 .8-1 1.7 M12 17h.01",
  };
  return (
    <svg className="hop-icon" data-mode={mode} width="18" height="18" viewBox="0 0 24 24" aria-hidden="true" style={{ opacity: faint ? 0.55 : 1 }}>
      <path d={paths[mode] ?? paths.question} fill="none" stroke={color} strokeWidth="1.7" strokeLinejoin="round" strokeLinecap="round" />
    </svg>
  );
}

/** ItineraryGapRow: a thin rule with 글 / 장소 icons that open their titles on hover or focus. */
/** The last photo of the photo row before `index` and the first photo of the row at `index`; null without a photo row before it. */
function gapEnds(entries: ItineraryEntry[], index: number): [string, string] | null {
  const here = entries[index];
  const before = entries.slice(0, index).reverse().find((e) => e.kind === "photos" && e.photoIDs.length > 0);
  if (!before || !here.photoIDs.length) return null;
  return [before.photoIDs[before.photoIDs.length - 1], here.photoIDs[0]];
}

function lastPhotoOf(entries: ItineraryEntry[]): string | undefined {
  const row = [...entries].reverse().find((e) => e.kind === "photos" && e.photoIDs.length > 0);
  return row?.photoIDs[row.photoIDs.length - 1];
}

function GapLine({ onText, onPlace, onRoute, photos }: { onText(): void; onPlace?(): void; onRoute?(): void; photos?: { load(): Promise<GapPhoto[]>; add(ids: string[]): Promise<void> } }) {
  const [open, setOpen] = useState(false);
  const [list, setList] = useState<GapPhoto[] | null>(null);
  const toggle = () => {
    if (open) { setOpen(false); return; }
    setOpen(true); setList(null);
    void photos!.load().then(setList).catch(() => setList([]));
  };
  return (
    <>
    <div className="gap-line" role="group" aria-label="이 자리에 넣기">
      <span className="gap-rule" />
      <button type="button" className="gap-button" title="여기에 글 쓰기" onClick={onText}>
        <svg width="12" height="12" viewBox="0 0 24 24" fill="none" stroke="currentColor" strokeWidth="2" strokeLinecap="round" aria-hidden="true"><path d="M4 6h16M4 12h10M4 18h14" /></svg><span className="gap-title">글</span>
      </button>
      {photos && <button type="button" className={`gap-button${open ? " open" : ""}`} aria-pressed={open} title={open ? "사진 넣기 닫기" : "여기에 사진 넣기: 여행에서 뺀 사진과 이 시간에 찍은 보관함 사진"} onClick={toggle}>
        <svg width="12" height="12" viewBox="0 0 24 24" fill="none" stroke="currentColor" strokeWidth="2" strokeLinecap="round" strokeLinejoin="round" aria-hidden="true"><rect x="3" y="5" width="18" height="14" rx="2" /><path d="M3 16l5-5 4 4 3-3 6 6" /></svg><span className="gap-title">사진</span>
      </button>}
      {onPlace && <button type="button" className="gap-button" title="사진 없이 들른 곳을 여기에 넣기 · 이름을 쓰거나 지도를 클릭해 정하기" onClick={onPlace}>
        <svg width="12" height="12" viewBox="0 0 24 24" fill="none" stroke="currentColor" strokeWidth="2" strokeLinecap="round" strokeLinejoin="round" aria-hidden="true"><path d="M12 21s7-6.2 7-11a7 7 0 0 0-14 0c0 4.8 7 11 7 11z" /><circle cx="12" cy="10" r="2.5" /></svg><span className="gap-title">장소</span>
      </button>}
      {onRoute && <button type="button" className="gap-button" title="여기서 경로 그리기 · 지도를 눌러 지나간 점을 더하고 Return으로 저장합니다" onClick={onRoute}>
        <svg width="12" height="12" viewBox="0 0 24 24" fill="none" stroke="currentColor" strokeWidth="2" strokeLinecap="round" strokeLinejoin="round" aria-hidden="true"><circle cx="6" cy="18" r="2" /><circle cx="18" cy="6" r="2" /><path d="M8 18h6a4 4 0 0 0 0-8h-4a4 4 0 0 1 0-8" /></svg><span className="gap-title">경로</span>
      </button>}
      <span className="gap-rule" />
    </div>
    {open && (
      <div className="gap-photos">
        {list === null ? <span className="caption supporting">불러오는 중…</span>
          : list.length === 0 ? <span className="caption supporting">넣을 수 있는 사진이 없습니다</span>
          : list.map((g) => (
            <button key={g.photoID} type="button" className="gap-photo" title={[g.localTime, g.filename, g.removedFromTrip ? "여행에서 뺀 사진" : "보관함 사진"].filter(Boolean).join(" · ")}
              onClick={() => { void photos!.add([g.photoID]).then(() => setOpen(false)); }}>
              <Thumb photoID={g.photoID} fallback={g.thumbPath ?? undefined} loading="lazy" />
            </button>
          ))}
      </div>
    )}
    </>
  );
}

/** The landing box of one gap (ItineraryGap in 옮기기 상태): what letting go here does and the time the photos take. */
function LandingBox({ gap, moving, inner }: { gap?: LandingGap; moving: { active: string | null; hover(id: string | null): void; land(gap: LandingGap): void }; inner?: boolean }) {
  if (!gap) return null;
  const active = moving.active === gap.id;
  return (
    <button type="button" className={`landing-box${active ? " active" : ""}${inner ? " inner" : ""}`} data-gap={gap.id} aria-label={`${gap.outcome} · ${gap.time}`}
      onMouseEnter={() => moving.hover(gap.id)} onMouseLeave={() => moving.hover(null)} onFocus={() => moving.hover(gap.id)} onClick={() => moving.land(gap)}
      onDragOver={(e) => { e.preventDefault(); e.dataTransfer.dropEffect = "move"; moving.hover(gap.id); }} onDragLeave={() => moving.hover(null)}
      onDrop={(e) => { e.preventDefault(); moving.land(gap); }}>
      <span className="landing-plus" aria-hidden="true">＋</span>
      {active && <span className="landing-text">{gap.outcome} · {gap.time}</span>}
    </button>
  );
}
