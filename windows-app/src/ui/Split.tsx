import { useRef, useState, type ReactNode } from "react";
import { showMenu } from "./ContextMenu";

/** ArchiveResizableSplit: two panes side by side with a divider to drag; the fraction is remembered. */
export function Split({ storageKey, first, second, minFirst, minSecond, label, axis = "horizontal" }: {
  storageKey: string; first: ReactNode; second: ReactNode; minFirst: number; minSecond: number; label: string;
  /** vertical: one pane above the other (the two maps), moved with the up and down arrows. */
  axis?: "horizontal" | "vertical";
}) {
  const vertical = axis === "vertical";
  const box = useRef<HTMLDivElement>(null);
  const stored = Number(localStorage.getItem(storageKey));
  const fraction = useRef(stored > 0 && stored < 1 ? stored : 0.5);
  const [percent, setPercent] = useState(Math.round(fraction.current * 100));
  const apply = (f: number) => { box.current?.style.setProperty("--split", `${f * 100}%`); setPercent(Math.round(f * 100)); };
  // The arrow keys move the divider by 5 percent, as the Mac's divider does.
  const nudge = (e: React.KeyboardEvent) => {
    const [less, more] = vertical ? ["ArrowUp", "ArrowDown"] : ["ArrowLeft", "ArrowRight"];
    const step = e.key === less ? -0.05 : e.key === more ? 0.05 : 0;
    const rect = box.current?.getBoundingClientRect();
    const width = (vertical ? rect?.height : rect?.width) ?? 0;
    const ends = e.key === "Home" ? "min" : e.key === "End" ? "max" : null;
    if ((!step && !ends) || !width) return;
    e.preventDefault();
    fraction.current = ends === "min" ? minFirst / width : ends === "max" ? 1 - minSecond / width
      : Math.min(1 - minSecond / width, Math.max(minFirst / width, fraction.current + step));
    apply(fraction.current);
    localStorage.setItem(storageKey, String(fraction.current));
  };

  // The divider's context menu (ArchiveResizableSplit): half and half, or one side wider.
  const menu = (e: React.MouseEvent) => {
    e.preventDefault();
    const width = (vertical ? box.current?.getBoundingClientRect().height : box.current?.getBoundingClientRect().width) ?? 0;
    const set = (f: number) => {
      if (!width) return;
      fraction.current = Math.min(1 - minSecond / width, Math.max(minFirst / width, f));
      apply(fraction.current);
      localStorage.setItem(storageKey, String(fraction.current));
    };
    showMenu(e.clientX, e.clientY, [
      { title: "절반씩 보기", run: () => set(0.5) },
      { title: "앞쪽 영역 넓게", run: () => set(0.65) },
      { title: "뒤쪽 지도·기록 넓게", run: () => set(0.35) },
    ]);
  };
  const drag = (event: React.PointerEvent) => {
    const el = box.current!;
    const rect = el.getBoundingClientRect();
    (event.target as Element).setPointerCapture(event.pointerId);
    const size = vertical ? rect.height : rect.width;
    const moveTo = (x: number) => {
      const px = Math.min(size - minSecond, Math.max(minFirst, x - (vertical ? rect.top : rect.left)));
      fraction.current = px / size;
      apply(fraction.current);
    };
    const move = (e: PointerEvent) => moveTo(vertical ? e.clientY : e.clientX);
    const up = () => {
      window.removeEventListener("pointermove", move);
      window.removeEventListener("pointerup", up);
      localStorage.setItem(storageKey, String(fraction.current));
    };
    window.addEventListener("pointermove", move);
    window.addEventListener("pointerup", up);
  };
  return (
    <div className={vertical ? "split vertical" : "split"} ref={box} style={{ ["--split" as string]: `${fraction.current * 100}%`, ["--min-first" as string]: `${minFirst}px`, ["--min-second" as string]: `${minSecond}px` }}>
      <div className="split-first">{first}</div>
      <div className="split-divider" role="separator" aria-label={label} aria-orientation={vertical ? "horizontal" : "vertical"} tabIndex={0} aria-valuemin={0} aria-valuemax={100} aria-valuenow={percent} aria-valuetext={`${percent}퍼센트`} onPointerDown={drag} onKeyDown={nudge} onContextMenu={menu} />
      <div className="split-second">{second}</div>
    </div>
  );
}
