import { useEffect, useRef, useState } from "react";
import { platform } from "../platform";

/** A photo of a map spot as the preview shows it: its cached thumbnail and its local time. */
export interface PreviewPhoto { photoID: string; thumbPath?: string; localTime?: string }

// RecallMapPhotoStripLayout: 160×120 photos, three side by side, the opened grid three rows high.
export const THUMB = { width: 160, height: 120 };
const SPACING = 8, PADDING = 12, CAPTION = 20, VISIBLE = 3, MAX_ROWS = 3;
const CELL = { width: THUMB.width, height: THUMB.height + CAPTION };

/** The preview's size for a spot of `count` photos, closed to a row or opened to the grid. */
export function previewSize(count: number, expanded: boolean) {
  const columns = Math.min(Math.max(count, 1), VISIBLE);
  const rows = expanded ? Math.min(Math.ceil(Math.max(count, 1) / VISIBLE), MAX_ROWS) : 1;
  return {
    width: columns * CELL.width + (columns - 1) * SPACING + 2 * PADDING,
    height: rows * CELL.height + (rows - 1) * SPACING + CAPTION + SPACING + 2 * PADDING,
  };
}

/**
 * RecallMapPhotoHoverPreview: cached previews only. Hovering never changes the selection or the camera;
 * a click on a photo selects it, a double click opens its day in the itinerary with the photo shown large.
 * Up to three photos in a row from the first; a spot of more scrolls that row sideways (wheel or arrow
 * keys), and "사진 N장" opens it into a grid three wide and up to three rows high.
 */
export function PhotoHoverPreview({ photos, count, dayLabel, selectedID, captionBelow, style, onChoose, onOpen, onHover, onResize }: {
  /** null while the thumbnails are being looked up. */
  photos: PreviewPhoto[] | null;
  count: number;
  dayLabel: string;
  selectedID: string | null;
  /** The preview stands above its marker and grows upward: the caption goes under the photos. */
  captionBelow: boolean;
  style: React.CSSProperties;
  onChoose(photoID: string): void;
  onOpen(photoID: string): void;
  onHover(inside: boolean): void;
  onResize(expanded: boolean): void;
}) {
  const [expanded, setExpanded] = useState(false);
  const [leading, setLeading] = useState(0);
  const body = useRef<HTMLDivElement>(null);
  const carry = useRef(0);
  const scrolls = count > VISIBLE;
  const size = previewSize(count, expanded);
  const shown = expanded
    ? [leading + 1, Math.min(count, leading + VISIBLE * MAX_ROWS)]
    : [leading + 1, Math.min(count, leading + VISIBLE)];

  // The scroll view follows the leading photo, and scrolling by hand sets it.
  const scrollTo = (index: number, smooth = true) => {
    const element = body.current;
    if (!element) return;
    const behavior: ScrollBehavior = smooth ? "smooth" : "auto";
    if (expanded) element.scrollTo({ top: Math.floor(index / VISIBLE) * (CELL.height + SPACING), behavior });
    else element.scrollTo({ left: index * (CELL.width + SPACING), behavior });
  };
  const step = (by: number) => {
    const last = expanded ? Math.max(0, (Math.ceil(count / VISIBLE) - MAX_ROWS) * VISIBLE) : Math.max(0, count - VISIBLE);
    const next = Math.min(last, Math.max(0, leading + by));
    if (next === leading) return false;
    setLeading(next);
    scrollTo(next);
    return true;
  };
  useEffect(() => { scrollTo(leading, false); }, [expanded]);

  const toggle = () => {
    // Opens the grid at the row that holds the photo the row stood at; closes back to that row's first.
    const next = expanded ? leading : Math.floor(leading / VISIBLE) * VISIBLE;
    setExpanded(!expanded);
    setLeading(next);
    onResize(!expanded);
  };

  const caption = (
    <div className="map-preview-caption">
      <span>{dayLabel}</span>
      {scrolls && <span className="supporting tabular">{shown[0]}–{shown[1]} / {count}</span>}
      <span className="spacer" />
      {scrolls && (
        <button type="button" className="borderless" onClick={toggle}
          title={expanded ? "사진들을 한 줄로 접습니다" : captionBelow ? "이 자리의 사진을 위로 펼쳐 봅니다" : "이 자리의 사진을 아래로 펼쳐 봅니다"}
          aria-label={expanded ? `사진 ${count}장 접기` : `사진 ${count}장 펼치기`}>
          사진 {count}장 <span aria-hidden="true">{expanded ? "▴" : "▾"}</span>
        </button>
      )}
    </div>
  );
  const cells = (photos ?? []).map((photo) => (
    <div key={photo.photoID} className="map-preview-cell">
      <button type="button" className={`map-preview-photo${photo.photoID === selectedID ? " selected" : ""}`}
        title="클릭하면 이 사진을 선택하고, 두 번 클릭하면 일정에서 크게 봅니다." aria-label="사진" aria-pressed={photo.photoID === selectedID}
        onClick={() => onChoose(photo.photoID)} onDoubleClick={() => onOpen(photo.photoID)}>
        {photo.thumbPath ? <img src={platform.fileUrl(photo.thumbPath)} alt="" draggable={false} loading="lazy" /> : <span className="photo-missing" />}
      </button>
      <span className="caption supporting">{photo.localTime ?? " "}</span>
    </div>
  ));
  const photosBox = (
    <div ref={body} className={`map-preview-body${expanded ? " grid" : ""}`} tabIndex={scrolls ? 0 : -1}
      style={{ width: size.width - 2 * PADDING, height: size.height - 2 * PADDING - CAPTION - SPACING }}
      onKeyDown={(e) => {
        const by = expanded ? ({ ArrowUp: -VISIBLE, ArrowDown: VISIBLE } as Record<string, number>)[e.key]
          : ({ ArrowLeft: -1, ArrowRight: 1 } as Record<string, number>)[e.key];
        if (by && step(by)) e.preventDefault();
      }}
      onWheel={(e) => {
        if (!scrolls) return;
        // A wheel that turns up and down moves the row sideways: a notch is one photo, a trackpad a photo per stretch.
        if (expanded) {
          carry.current += e.deltaY;
          const rows = Math.trunc(carry.current / 60);
          if (rows) { carry.current -= rows * 60; step(rows * VISIBLE); }
        } else if (Math.abs(e.deltaY) >= Math.abs(e.deltaX)) {
          carry.current += e.deltaY;
          const photos = Math.trunc(carry.current / (e.deltaMode === 1 ? 1 : 50));
          if (photos) { carry.current = 0; step(photos); }
        }
      }}>
      {photos === null ? <span className="map-preview-loading" aria-label="불러오는 중" /> : cells}
    </div>
  );
  return (
    <div className="map-photo-preview" style={{ ...style, width: size.width }} role="dialog" aria-label={`${dayLabel} · 사진 ${count}장`}
      onMouseEnter={() => onHover(true)} onMouseLeave={() => onHover(false)} onMouseDown={(e) => e.stopPropagation()}>
      {captionBelow ? <>{photosBox}{caption}</> : <>{caption}{photosBox}</>}
    </div>
  );
}
