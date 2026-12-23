import { useEffect, useRef, useState } from "react";
import type { DaySummary } from "../core/api";
import { dayColor } from "../map/lineStyle";
import { photos, stripDate } from "./format";

type Entry = { kind: "day"; day: DaySummary } | { kind: "empty"; run: DaySummary[] };

/** RecallDayNavigator: the trip's days in a column; three or more empty days in a row fold into one row. */
export function DayNavigator({ days, selected, onSelect, dark, writing, onDropPhotos }: {
  /** A photo dragged onto a day opens that day with the photo in 옮기기 상태 (RecallDayNavigator.dropDestination). */
  onDropPhotos?(day: DaySummary, photoIDs: string[]): void;
  days: DaySummary[];
  selected: DaySummary;
  onSelect(day: DaySummary): void;
  dark: boolean;
  /** "일기 3/7일": days written of the days with something to write about. */
  writing?: { written: number; of: number };
}) {
  const [unfolded, setUnfolded] = useState<Set<string>>(new Set());
  const list = useRef<HTMLDivElement>(null);
  const [over, setOver] = useState<string | null>(null);
  useEffect(() => { setUnfolded(new Set()); }, [selected.id]);
  useEffect(() => {
    list.current?.querySelector(`[data-day="${selected.id}"]`)?.scrollIntoView({ block: "center" });
  }, [selected.id]);

  const entries: Entry[] = [];
  let run: DaySummary[] = [];
  const flush = () => {
    if (run.length >= 3) entries.push({ kind: "empty", run });
    else entries.push(...run.map((day) => ({ kind: "day" as const, day })));
    run = [];
  };
  for (const day of days) {
    if (day.photoCount === 0 && !day.journal && day.id !== selected.id && !unfolded.has(day.id)) run.push(day);
    else { flush(); entries.push({ kind: "day", day }); }
  }
  flush();

  const move = (delta: number) => {
    const index = days.findIndex((d) => d.id === selected.id);
    const next = days[index + delta];
    if (next) onSelect(next);
  };

  return (
    <div className="day-column">
    {writing && (
      <div className="day-writing" aria-label={`일기를 쓴 날 ${writing.of}일 중 ${writing.written}일`}>일기 {writing.written}/{writing.of}일</div>
    )}
    <div className="day-navigator" role="listbox" aria-label="여행 일차 선택" tabIndex={0} ref={list}
      onKeyDown={(e) => {
        if (e.key === "ArrowDown") { move(1); e.preventDefault(); }
        if (e.key === "ArrowUp") { move(-1); e.preventDefault(); }
      }}>
      {entries.map((entry) => {
        if (entry.kind === "empty") {
          const first = entry.run[0], last = entry.run[entry.run.length - 1];
          const title = `${first.number}–${last.number}일차`;
          return (
            <button key={`empty:${first.id}`} className="day-empty" aria-label={`${title}, 사진 없음`}
              onClick={() => { setUnfolded(new Set(entry.run.map((d) => d.id))); onSelect(first); }}>
              {title}
            </button>
          );
        }
        const day = entry.day;
        const date = stripDate(day.date);
        const isSelected = day.id === selected.id;
        return (
          <button key={day.id} data-day={day.id} role="option" aria-selected={isSelected}
            className={`day ${isSelected ? "selected" : ""}${over === day.id ? " drop-over" : ""}`} onClick={() => onSelect(day)}
            onDragOver={onDropPhotos ? (e) => { if (e.dataTransfer.types.includes("application/x-trailback-photo")) { e.preventDefault(); setOver(day.id); } } : undefined}
            onDragLeave={() => setOver(null)}
            onDrop={onDropPhotos ? (e) => { const id = e.dataTransfer.getData("application/x-trailback-photo"); setOver(null); if (id) { e.preventDefault(); onDropPhotos(day, [id]); } } : undefined}>
            <span className="day-bar" style={{ background: dayColor(day, dark ? "dark" : "light") }} />
            <span className="day-number">{day.number}일차</span>{" "}
            <span className="day-date">{date.weekday ? `${date.day} ${date.weekday}` : date.day}
              {day.journal && <><span className="day-journal" aria-hidden="true" /><span className="sr-only">, 일기 있음</span></>}</span>
            <span className="day-count">{day.photoCount > 0 ? photos(day.photoCount) : "사진 없음"}</span>
          </button>
        );
      })}
    </div>
    </div>
  );
}
