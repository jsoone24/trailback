import { pressedLetter } from "./format";
import { useEffect, useRef, useState } from "react";
import type { Core, DayPhoto } from "../core/api";
import { platform } from "../platform";
import { useFocusTrap } from "./modalFocus";

/** The large preview (PhotoPreviewOverlay): space or Esc closes it, arrows step through the day. */
export function PhotoPreview({ core, photo, onClose, onStep, filePath }: {
  /** A memo's attachment: a file on disk, not a library photo (JournalNotebookContentView opens it in this same large view). */
  filePath?: string;
  core: Core;
  photo: DayPhoto;
  onClose(): void;
  onStep(delta: number): void;
}) {
  const [path, setPath] = useState<string | null>(photo.thumbPath ?? null);
  const [caption, setCaption] = useState("사진을 불러오는 중…");
  useEffect(() => {
    if (filePath) {
      let live = true;
      setCaption("첨부 사진 · 원본은 그대로 유지됩니다.");
      void platform.allowDirectory(filePath.replace(/[\\/][^\\/]+$/, "")).then(() => { if (live) setPath(filePath); }).catch(() => { if (live) { setPath(null); setCaption("첨부 사진을 열 수 없습니다."); } });
      return () => { live = false; };
    }
    let live = true;
    setPath(photo.thumbPath ?? null);
    setCaption(photo.thumbPath ? "저장된 미리보기 · 원본을 확인하는 중…" : "사진을 불러오는 중…");
    const size = Math.round(Math.max(window.innerWidth, window.innerHeight) * window.devicePixelRatio);
    core.photoPreview(photo.photoID, size).then(async (result) => {
      if (!live) return;
      if (!result.path) { setCaption("사용할 수 있는 미리보기가 없습니다."); return; }
      setCaption(result.isStoredPreview ? "저장된 미리보기 · 원본을 사용할 수 없습니다." : "원본 비율 · 원본은 그대로 유지됩니다.");
      if (!result.isStoredPreview) await platform.allowDirectory(result.path.replace(/[\\/][^\\/]+$/, ""));
      if (live) setPath(result.path);
    }).catch(() => { if (live) setCaption("저장된 미리보기"); });
    return () => { live = false; };
  }, [core, photo.photoID, photo.thumbPath, filePath]);

  // PhotoZoomState: 맞춤 (fit) or a scale, turned in quarter steps; only the view changes, never the original.
  const STEPS = [0.25, 0.5, 0.75, 1, 1.5, 2, 3, 4, 6, 8];
  const [scale, setScale] = useState<number | null>(null); // null = fit
  const [turns, setTurns] = useState(0);
  const [offset, setOffset] = useState({ x: 0, y: 0 });
  const [natural, setNatural] = useState<{ w: number; h: number } | null>(null);
  const viewer = useRef<HTMLDivElement>(null);
  useFocusTrap(viewer);
  const image = useRef<HTMLImageElement>(null);
  const drag = useRef<{ x: number; y: number; ox: number; oy: number } | null>(null);
  useEffect(() => { setScale(null); setTurns(0); setOffset({ x: 0, y: 0 }); setNatural(null); }, [photo.photoID]);
  const fitScale = () => {
    const el = image.current;
    if (!el || !natural) return 1;
    const sideways = Math.abs(turns) % 2 === 1;
    const w = sideways ? natural.h : natural.w, h = sideways ? natural.w : natural.h;
    return Math.min(window.innerWidth * 0.94 / w, window.innerHeight * 0.82 / h);
  };
  const shown = scale ?? fitScale();
  const readout = scale === null ? "맞춤" : `${Math.round(scale * 100)}%`;
  const zoomTo = (next: number | null) => { setScale(next); if (next === null) setOffset({ x: 0, y: 0 }); };
  const zoomIn = () => zoomTo(STEPS.find((v) => v > shown + 0.001) ?? STEPS.at(-1)!);
  const zoomOut = () => zoomTo([...STEPS].reverse().find((v) => v < shown - 0.001) ?? STEPS[0]);
  const canReset = scale !== null || turns % 4 !== 0;
  const reset = () => { setScale(null); setTurns(0); setOffset({ x: 0, y: 0 }); };
  const toggleActual = () => zoomTo(scale === null ? 1 : null);

  useEffect(() => {
    const key = (e: KeyboardEvent) => {
      const mod = e.ctrlKey || e.metaKey;
      if (mod && !e.shiftKey && !e.altKey) {
        const k = /^Key[A-Z]$/.test(e.code) ? pressedLetter(e) : e.key.toLowerCase();
        if (k === "l") { setTurns((t) => t - 1); e.preventDefault(); e.stopPropagation(); return; }
        if (k === "r") { setTurns((t) => t + 1); e.preventDefault(); e.stopPropagation(); return; }
        if (k === "=" || k === "+") { zoomIn(); e.preventDefault(); e.stopPropagation(); return; }
        if (k === "-") { zoomOut(); e.preventDefault(); e.stopPropagation(); return; }
        if (k === "0") { reset(); e.preventDefault(); e.stopPropagation(); return; }
      }
      if (e.key === "Escape" || e.key === " ") { onClose(); e.preventDefault(); }
      if (e.key === "ArrowRight" && !filePath) { onStep(1); e.preventDefault(); }
      if (e.key === "ArrowLeft" && !filePath) { onStep(-1); e.preventDefault(); }
    };
    window.addEventListener("keydown", key, true);
    return () => window.removeEventListener("keydown", key, true);
  });

  // 확대용 원본: past 100% of the loaded pixels, ask the core for a sharper read (PhotoLargePreview.sharpen).
  const askedSize = useRef(0);
  const storedOnly = useRef(false);
  useEffect(() => { askedSize.current = 0; storedOnly.current = !!filePath; }, [photo.photoID, filePath]);
  useEffect(() => {
    if (!natural || storedOnly.current) return;
    const loaded = Math.max(natural.w, natural.h);
    const target = Math.min(8192, Math.ceil(loaded * shown * window.devicePixelRatio));
    if (shown * window.devicePixelRatio <= 1 || target <= loaded || target <= askedSize.current) return;
    let live = true;
    const timer = window.setTimeout(() => {
      const shownCaption = caption;
      setCaption("확대용 원본을 읽는 중…");
      core.photoPreview(photo.photoID, target).then(async (result) => {
        if (!live) return;
        askedSize.current = target;
        if (!result.path || result.isStoredPreview) { storedOnly.current = result.isStoredPreview; setCaption("확대용 원본을 읽지 못해 지금 해상도로 보여 줍니다."); return; }
        await platform.allowDirectory(result.path.replace(/[\\/][^\\/]+$/, ""));
        if (!live) return;
        setPath(result.path);
        setCaption("확대용 고해상도 · 원본은 그대로 유지됩니다.");
      }).catch(() => { if (live) { askedSize.current = target; setCaption("확대용 원본을 읽지 못해 지금 해상도로 보여 줍니다."); } });
      void shownCaption;
    }, 300);
    return () => { live = false; window.clearTimeout(timer); };
  }, [natural, shown, core, photo.photoID]);

  const header = photo.filename ?? "";
  return (
    <div className="preview" role="dialog" aria-modal="true" ref={viewer} aria-label={photo.filename ?? "사진"} onClick={(e) => { if (e.target === e.currentTarget) onClose(); }}
      onWheel={(e) => { if ((e.ctrlKey || e.altKey) && e.deltaY !== 0) { (e.deltaY < 0 ? zoomIn : zoomOut)(); } }}>
      <div className="preview-bar" onClick={(e) => e.stopPropagation()}>
        <span className="preview-caption preview-title">{header}<span className="preview-note"> · {caption}</span></span>
        <span className="spacer" />
        <span className="preview-group">
        <button title="축소 (Ctrl+−)" aria-label="축소" disabled={shown <= STEPS[0]} onClick={zoomOut}>−</button>
        <button className="tabular preview-readout" aria-label={scale === null ? "창에 맞춤" : `배율 ${readout}`} title={scale === null ? "원본 화소 100%로 보기 · 사진을 두 번 눌러도 됩니다" : "창에 맞추기 · 사진을 두 번 눌러도 됩니다"} onClick={toggleActual}>{readout}</button>
        <button title="확대 (Ctrl++)" aria-label="확대" disabled={shown >= STEPS.at(-1)!} onClick={zoomIn}>+</button>
        </span>
        <span className="preview-group">
        <button title="왼쪽으로 돌리기 (Ctrl+L) · 보기에만 적용되고 원본은 그대로입니다" aria-label="왼쪽으로 돌리기" onClick={() => setTurns((t) => t - 1)}>↺</button>
        <button title="오른쪽으로 돌리기 (Ctrl+R) · 보기에만 적용되고 원본은 그대로입니다" aria-label="오른쪽으로 돌리기" onClick={() => setTurns((t) => t + 1)}>↻</button>
        </span>
        <button title="원래대로 (Ctrl+0)" aria-label="원래대로" disabled={!canReset} onClick={reset}>원래대로</button>
        <button title="닫기 (Space · Esc)" onClick={onClose}>닫기</button>
      </div>
      <div className="preview-stage" onClick={(e) => { if (e.target === e.currentTarget) onClose(); }}>
        {path ? (
          <img ref={image} src={platform.fileUrl(path)} alt={photo.filename ?? ""} draggable={false}
            onLoad={(e) => setNatural({ w: e.currentTarget.naturalWidth, h: e.currentTarget.naturalHeight })}
            onDoubleClick={toggleActual}
            onPointerDown={(e) => { drag.current = { x: e.clientX, y: e.clientY, ox: offset.x, oy: offset.y }; e.currentTarget.setPointerCapture(e.pointerId); }}
            onPointerMove={(e) => { const d = drag.current; if (d && scale !== null) setOffset({ x: d.ox + e.clientX - d.x, y: d.oy + e.clientY - d.y }); }}
            onPointerUp={() => { drag.current = null; }}
            style={{ transform: `translate(${offset.x}px, ${offset.y}px) rotate(${turns * 90}deg) scale(${shown})`, cursor: scale === null ? "zoom-in" : "grab" }} />
        ) : <div className="preview-missing">미리보기가 없습니다</div>}
      </div>
    </div>
  );
}
