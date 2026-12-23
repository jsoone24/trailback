import { memo, useEffect, useRef, useState, type ReactNode } from "react";
import type { DayItineraryResult, DayPhoto, DaySummary, MapCollection } from "../core/api";
import { Itinerary } from "./Itinerary";

type DayRead = [MapCollection, { photos: DayPhoto[] }, DayItineraryResult | null];

/**
 * One day of the list (RecallVerticalTimelineView lists every day). The day in hand gets the screen's own parts (`slots`:
 * the tray, the notices, the itinerary with every edit, the photos without a place); any other day shows its itinerary as
 * read from the day cache, drawn by the same Itinerary in the same place of the block, so the picture under a press is
 * the same one after the day becomes the day in hand and the press carries on into its edit. Days far from the one in
 * hand are only a block of their last known height, so a long trip stays light.
 */
export const DayBlock = memo(function DayBlock({ day, active, slots, near, read, dark, heights, onActivate, onOpen, onResize }: {
  day: DaySummary;
  active: boolean;
  /** The six parts of the day in hand, in order: tray, clock doubts, unused modes, new-block bar, itinerary, unplaced photos. */
  slots?: ReactNode[];
  near: boolean;
  read(id: string): Promise<DayRead>;
  dark: boolean;
  heights: Map<string, number>;
  onActivate(dayID: string, photoID?: string): void;
  onOpen(photo: DayPhoto): void;
  /** The block's height changed from `before` to `after` (so the list can keep what is on screen where it stands). */
  onResize(dayID: string, before: number, after: number): void;
}) {
  const [data, setData] = useState<DayRead | null>(null);
  const [failed, setFailed] = useState(false);
  const box = useRef<HTMLElement | null>(null);
  useEffect(() => {
    if (!near || active) return;
    let live = true;
    read(day.id).then((d) => { if (live) { setData(d); setFailed(false); } }).catch(() => { if (live) setFailed(true); });
    return () => { live = false; };
  }, [near, active, read, day.id]);
  useEffect(() => {
    const el = box.current;
    if (!el || !(near || active) || !(data || active) || typeof ResizeObserver === "undefined") return;
    let before = heights.get(day.id) ?? 360;
    const watch = new ResizeObserver(() => { const after = el.offsetHeight; if (after !== before) onResize(day.id, before, after); before = after; heights.set(day.id, after); });
    watch.observe(el);
    return () => watch.disconnect();
  }, [near, active, !!data, day.id, heights, onResize]);
  const rows = data?.[2];
  const passive = near && rows && data
    ? <Itinerary day={day} entries={rows.entries} photos={data[1].photos} warning={rows.warning} dark={dark}
        selectedPhotoID={null} onSelect={(id) => onActivate(day.id, id)} onOpen={onOpen}
        journal={rows.journal} invitation={rows.invitation} />
    : near && failed ? <div className="story-empty supporting">이 날의 일정을 읽지 못했습니다</div>
    : near ? <div className="story-empty supporting" role="status"><div className="spinner" aria-hidden="true" /> {day.number}일차를 불러오는 중…</div>
    : null;
  // The same six places whether or not the day is in hand, so what stands in a place stays where it is.
  return (
    <section ref={box} className={`day-section ${active ? "active" : "passive"}`} data-day-section={day.id}
      style={!active && (!near || !rows) ? { minHeight: heights.get(day.id) ?? 360 } : undefined}
      onPointerDownCapture={active ? undefined : () => onActivate(day.id)}>
      {active ? slots?.[0] : null}
      {active ? slots?.[1] : null}
      {active ? slots?.[2] : null}
      {active ? slots?.[3] : null}
      {active ? slots?.[4] : passive}
      {active ? slots?.[5] : null}
    </section>
  );
});
