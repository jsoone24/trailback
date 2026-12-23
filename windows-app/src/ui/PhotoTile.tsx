import type { LibraryPhoto } from "../core/api";
import { Thumb } from "./Thumb";
import { showMenu, type MenuItem } from "./ContextMenu";

/** PhotoTileView: the preview, the file name and the facts under it. */
export function PhotoTile({ photo, selected, showsMark, onSelect, onOpen, onContextMenu, menu, height = 156 }: {
  /** The whole right-click menu, when the screen has more than 이 여행에서 보기. */
  menu?: MenuItem[];
  photo: LibraryPhoto; selected: boolean; showsMark?: boolean; onSelect(): void; onOpen?(): void;
  /** 이 여행에서 보기, from the tile's right-click menu. */
  onContextMenu?(): void; height?: number;
}) {
  const label = [photo.filename, photo.localTimestamp ?? "촬영 날짜 없음",
    photo.timeNote ?? null,
    photo.missing ? "원본 연결 끊김" : null, photo.changed ? "원본 변경됨" : null].filter(Boolean).join(", ");
  return (
    <button type="button" className={`library-tile ${selected ? "selected" : ""}`} data-photo={photo.photoID} onClick={onSelect} onDoubleClick={onOpen}
      onContextMenu={menu ? (e) => { e.preventDefault(); onSelect(); showMenu(e.clientX, e.clientY, menu); }
        : onContextMenu ? (e) => { e.preventDefault(); onSelect(); showMenu(e.clientX, e.clientY, [{ title: "이 여행에서 보기", run: onContextMenu }]); } : undefined}
      title={photo.missing ? `원본에 연결할 수 없습니다. 저장된 미리보기를 표시합니다.\n${photo.relativePath}` : photo.relativePath}
      aria-label={label} aria-pressed={selected}>
      <span className="library-tile-image" style={{ height }}>
        <Thumb photoID={photo.photoID} fallback={photo.thumbPath} loading="lazy" />
        {showsMark && <span className={`tile-mark ${selected ? "on" : ""}`} aria-hidden="true">{selected ? "✓" : ""}</span>}
      </span>
      <span className="library-tile-name">{photo.filename}</span>
      {photo.timeNote && <span className="library-tile-fact">{photo.timeNote}</span>}
      {photo.companionCount > 0 && <span className="library-tile-fact">RAW + JPEG</span>}
      {photo.contentMatch && (
        <span className="library-tile-match supporting">
          <span className="caption">{photo.contentMatch.semanticOnly ? "뜻이 비슷한 설명" : "검토한 설명에서 찾음"}</span>
          <span className="callout library-tile-excerpt">{photo.contentMatch.excerpt}</span>
        </span>
      )}
      {photo.duplicateCount > 0 && <span className="library-tile-fact">{photo.duplicateNote ?? `내용이 같은 사진 ${photo.duplicateCount}개`}</span>}
    </button>
  );
}
