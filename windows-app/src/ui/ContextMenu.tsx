import { useEffect, useRef, useState } from "react";

/** A right-click menu (the Mac's .contextMenu), drawn by the page so it looks the same everywhere. */
export interface MenuItem { title: string; run(): void; disabled?: boolean; destructive?: boolean; divider?: boolean;
  /** A choice of a picker (the Mac menu's Picker): a check mark before the one in use. */
  checked?: boolean;
  /** A greyed heading over a picker's choices. */
  heading?: boolean }

type Open = { x: number; y: number; items: MenuItem[] };
let setOpen: ((o: Open | null) => void) | null = null;

export function showMenu(x: number, y: number, items: MenuItem[]) { setOpen?.({ x, y, items }); }

export function ContextMenuHost() {
  const [open, set] = useState<Open | null>(null);
  const box = useRef<HTMLDivElement>(null);
  const before = useRef<HTMLElement | null>(null);
  useEffect(() => { setOpen = set; return () => { setOpen = null; }; }, []);
  // The keyboard takes the menu: focus moves to its first choice, the arrows walk it, and closing hands focus back.
  useEffect(() => {
    if (!open) return;
    before.current = document.activeElement instanceof HTMLElement ? document.activeElement : null;
    box.current?.querySelector<HTMLButtonElement>("button:not(:disabled)")?.focus();
    return () => { const b = before.current; before.current = null; if (b?.isConnected && (!document.activeElement || document.activeElement === document.body || box.current?.contains(document.activeElement))) b.focus(); };
  }, [open]);
  useEffect(() => {
    if (!open) return;
    const close = () => set(null);
    const key = (e: KeyboardEvent) => {
      if (e.key === "Escape") { close(); return; }
      const move = e.key === "ArrowDown" ? 1 : e.key === "ArrowUp" ? -1 : e.key === "Home" ? "first" : e.key === "End" ? "last" : 0;
      if (!move) return;
      const items = Array.from(box.current?.querySelectorAll<HTMLButtonElement>("button:not(:disabled)") ?? []);
      if (!items.length) return;
      e.preventDefault();
      const at = items.indexOf(document.activeElement as HTMLButtonElement);
      const next = move === "first" ? 0 : move === "last" ? items.length - 1 : (at + (move as number) + items.length) % items.length;
      items[next].focus();
    };
    window.addEventListener("mousedown", close);
    window.addEventListener("blur", close);
    window.addEventListener("keydown", key);
    return () => { window.removeEventListener("mousedown", close); window.removeEventListener("blur", close); window.removeEventListener("keydown", key); };
  }, [open]);
  if (!open) return null;
  const left = Math.min(open.x, window.innerWidth - 240), top = Math.min(open.y, window.innerHeight - open.items.length * 28 - 12);
  return (
    <div className="context-menu" role="menu" ref={box} style={{ left, top }} onMouseDown={(e) => e.stopPropagation()}>
      {open.items.map((item, i) => item.divider
        ? <div key={i} className="menu-divider" role="separator" />
        : item.heading ? <div key={i} className="menu-heading" role="presentation">{item.title}</div>
        : (
          <button key={i} role={item.checked === undefined ? "menuitem" : "menuitemradio"} aria-checked={item.checked}
            disabled={item.disabled} className={item.destructive ? "destructive-text" : ""}
            onClick={() => { set(null); item.run(); }}>
            {item.checked !== undefined && <span className="menu-check" aria-hidden="true">{item.checked ? "✓" : ""}</span>}{item.title}
          </button>
        ))}
    </div>
  );
}
