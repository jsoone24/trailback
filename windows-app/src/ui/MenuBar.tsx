import { pressedLetter } from "./format";
import { useEffect, useRef, useState } from "react";

/** One command in the menu bar: a title, its shortcut (Ctrl on Windows where the Mac uses ⌘), and whether it can run now. */
export interface Command { title: string; shortcut?: string; run(): void; enabled?: boolean; divider?: boolean;
  /** A section's name (the Mac menu's Section), greyed, over its items. */
  heading?: boolean;
  /** A submenu (the Mac's Menu inside a menu): this item opens it, its own shortcut is none. */
  submenu?: Command[] }
export interface Menu { title: string; items: Command[] }

/** Matches a key event against "Ctrl+Shift+E", "Ctrl+[", "Ctrl+0". */
function matches(e: KeyboardEvent, shortcut: string) {
  const parts = shortcut.split("+");
  const key = parts.pop()!.toLowerCase();
  const ctrl = parts.includes("Ctrl"), shift = parts.includes("Shift"), alt = parts.includes("Alt");
  return (e.ctrlKey || e.metaKey) === ctrl && e.shiftKey === shift && e.altKey === alt && (key.length === 1 && /[a-z]/.test(key) ? pressedLetter(e) : e.key.toLowerCase()) === key;
}

/**
 * The window's menu bar (JourneyApp's commands: 파일, 보기, 여행). Only commands that work are listed;
 * the rest come as their screens do. Shortcuts work whether or not a menu is open.
 */
export function MenuBar({ menus }: { menus: Menu[] }) {
  const [open, setOpen] = useState<number | null>(null);
  /** The submenu shown inside the open menu (its item's index). */
  const [sub, setSub] = useState<number | null>(null);
  useEffect(() => { setSub(null); }, [open]);
  const bar = useRef<HTMLDivElement>(null);
  const menusRef = useRef(menus);
  menusRef.current = menus;

  // From the keyboard (Alt alone, F10, the arrows): the first item of the menu takes the focus.
  const focusItems = useRef(false);
  const opener = useRef<HTMLElement | null>(null);
  const openFromKeyboard = (i: number) => {
    if (open === null) opener.current = document.activeElement as HTMLElement | null;
    focusItems.current = true; setOpen(i);
  };
  useEffect(() => {
    if (open === null || !focusItems.current) return;
    focusItems.current = false;
    bar.current?.querySelector<HTMLElement>(".menubar-menu button:not([disabled])")?.focus();
  }, [open]);
  useEffect(() => {
    let altAlone = false;
    const down = (e: KeyboardEvent) => { altAlone = e.key === "Alt" && !e.repeat; };
    const up = (e: KeyboardEvent) => {
      if (e.key === "Alt" && altAlone) { e.preventDefault(); if (open === null) openFromKeyboard(0); else { setOpen(null); opener.current?.focus?.(); } }
      altAlone = false;
    };
    window.addEventListener("keydown", down, true);
    window.addEventListener("keyup", up, true);
    return () => { window.removeEventListener("keydown", down, true); window.removeEventListener("keyup", up, true); };
  });
  useEffect(() => {
    const key = (e: KeyboardEvent) => {
      if (e.key === "F10" && !e.shiftKey) { e.preventDefault(); if (open === null) openFromKeyboard(0); return; }
      if (open !== null && (e.key === "ArrowRight" || e.key === "ArrowLeft")) {
        e.preventDefault(); openFromKeyboard((open + (e.key === "ArrowRight" ? 1 : -1) + menusRef.current.length) % menusRef.current.length); return;
      }
      if (open !== null && (e.key === "ArrowDown" || e.key === "ArrowUp")) {
        e.preventDefault();
        const items = Array.from(bar.current?.querySelectorAll<HTMLElement>(".menubar-menu button:not([disabled])") ?? []);
        const at = items.indexOf(document.activeElement as HTMLElement);
        const next = e.key === "ArrowDown" ? (at + 1) % items.length : (at <= 0 ? items.length - 1 : at - 1);
        items[next]?.focus(); return;
      }
      if (e.key === "Escape" && open !== null) { setOpen(null); opener.current?.focus?.(); return; }
      // A submenu's items answer to the submenu's own enabled state, and two items may share a key (the move modes
      // and the drawing modes both use Ctrl+Alt+1-4): the one that is enabled now takes it.
      const all = menusRef.current.flatMap((menu) => menu.items.flatMap((c) => (c.submenu
        ? c.submenu.map((s) => ({ ...s, enabled: c.enabled !== false && s.enabled !== false }))
        : [c])));
      // Korean/Japanese/Chinese composition owns the keys until it ends. A sheet or the large photo view owns the
      // window as the Mac's sheets do: no command runs under it but quitting.
      if (e.isComposing || e.keyCode === 229) return;
      const covered = document.querySelector(".dialog-backdrop, .preview") !== null;
      // The key is the menu's even when nothing runs: left alone, the browser would take Ctrl+R, Ctrl+N and the like.
      const hits = all.filter((item) => !item.heading && item.shortcut && matches(e, item.shortcut));
      if (hits.length > 0) {
        e.preventDefault();
        hits.find((item) => item.enabled !== false && (!covered || item.shortcut === "Ctrl+Q"))?.run();
      }
    };
    window.addEventListener("keydown", key);
    return () => window.removeEventListener("keydown", key);
  }, [open]);
  useEffect(() => {
    if (open === null) return;
    const close = (e: MouseEvent) => { if (!bar.current?.contains(e.target as Node)) setOpen(null); };
    window.addEventListener("mousedown", close);
    return () => window.removeEventListener("mousedown", close);
  }, [open]);

  return (
    <div className="menubar" role="menubar" ref={bar}>
      {menus.map((menu, i) => (
        <div key={menu.title} className="menubar-item">
          <button role="menuitem" aria-haspopup="menu" aria-expanded={open === i} className={open === i ? "on" : ""}
            onClick={() => setOpen(open === i ? null : i)} onMouseEnter={() => { if (open !== null) setOpen(i); }}>{menu.title}</button>
          {open === i && (
            <div className="context-menu menubar-menu" role="menu">
              {menu.items.map((item, j) => item.divider
                ? <div key={j} className="menu-divider" role="separator" />
                : item.heading ? <div key={j} className="menu-heading" role="presentation">{item.title}</div>
                : item.submenu ? (
                  <div key={j} className="menu-submenu-holder">
                    <button role="menuitem" aria-haspopup="menu" aria-expanded={sub === j} disabled={item.enabled === false}
                      onClick={() => setSub(sub === j ? null : j)} onMouseEnter={() => { if (item.enabled !== false) setSub(j); }}
                      onKeyDown={(e) => { if (e.key === "ArrowRight") { e.preventDefault(); e.stopPropagation(); setSub(j); } }}>
                      <span>{item.title}</span><span className="shortcut" aria-hidden="true">▸</span>
                    </button>
                    {sub === j && (
                      <div className="context-menu menu-submenu" role="menu">
                        {item.submenu.map((c, k) => (
                          <button key={k} role="menuitem" disabled={c.enabled === false} onClick={() => { setOpen(null); c.run(); }}>
                            <span>{c.title}</span>{c.shortcut && <span className="shortcut">{c.shortcut}</span>}
                          </button>
                        ))}
                      </div>
                    )}
                  </div>
                )
                : (
                  <button key={j} role="menuitem" disabled={item.enabled === false} onClick={() => { setOpen(null); item.run(); }}
                    onMouseEnter={() => setSub(null)}>
                    <span>{item.title}</span>{item.shortcut && <span className="shortcut">{item.shortcut}</span>}
                  </button>
                ))}
            </div>
          )}
        </div>
      ))}
    </div>
  );
}
