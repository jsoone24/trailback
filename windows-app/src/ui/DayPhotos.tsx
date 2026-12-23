import { Thumb } from "./Thumb";
import { useEffect, useRef } from "react";
import type { DayPhoto } from "../core/api";

/**
 * The day's photos in time order. Stands where the Mac app's day timeline (RecallDayTimelineView) stands
 * until day.itinerary exists; then the photos move into the itinerary's blocks.
 */
export function DayPhotos({ photos, selectedPhotoID, onSelect, onOpen }: {
  photos: DayPhoto[];
  selectedPhotoID: string | null;
  onSelect(id: string): void;
  onOpen(photo: DayPhoto): void;
}) {
  const grid = useRef<HTMLDivElement>(null);
  useEffect(() => {
    if (selectedPhotoID) grid.current?.querySelector(`[data-photo="${selectedPhotoID}"]`)?.scrollIntoView({ block: "nearest" });
  }, [selectedPhotoID]);

  if (photos.length === 0) return <div className="story-empty supporting">이날 찍은 사진이 없습니다</div>;
  const move = (delta: number) => {
    const index = photos.findIndex((p) => p.photoID === selectedPhotoID);
    const next = photos[Math.min(photos.length - 1, Math.max(0, index + delta))];
    if (next) onSelect(next.photoID);
  };
  return (
    <div className="photo-grid" ref={grid} role="listbox" aria-label="이날 사진" tabIndex={0}
      onKeyDown={(e) => {
        if (e.key === "ArrowRight") { move(1); e.preventDefault(); }
        if (e.key === "ArrowLeft") { move(-1); e.preventDefault(); }
        if (e.key === " " || e.key === "Enter") {
          const photo = photos.find((p) => p.photoID === selectedPhotoID);
          if (photo) { onOpen(photo); e.preventDefault(); }
        }
      }}>
      {photos.map((photo) => (
        <button key={photo.photoID} data-photo={photo.photoID} role="option" aria-selected={photo.photoID === selectedPhotoID}
          className={`photo-tile ${photo.photoID === selectedPhotoID ? "selected" : ""}`}
          onClick={() => onSelect(photo.photoID)} onDoubleClick={() => onOpen(photo)}
          title={[photo.filename, photo.localTime].filter(Boolean).join(" · ")}>
          <Thumb photoID={photo.photoID} fallback={photo.thumbPath} loading="lazy" />
          {photo.localTime && <span className="photo-time">{photo.localTime}</span>}
          {photo.placement === "estimated" && <span className="photo-estimated" title="앱이 앞뒤 사진으로 정한 위치">추정</span>}
        </button>
      ))}
    </div>
  );
}
