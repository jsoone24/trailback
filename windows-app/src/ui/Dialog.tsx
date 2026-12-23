import { useEffect, useRef, type ReactNode } from "react";
import { useFocusTrap } from "./modalFocus";

/** A sheet over the window (the Mac's .sheet / confirmationDialog). Esc cancels, Enter takes the default. */
export function Dialog({ title, children, onCancel, width = 420, label, large }: {
  title?: string; children: ReactNode; onCancel(): void; width?: number; label?: string; large?: boolean;
}) {
  const box = useRef<HTMLDivElement>(null);
  useFocusTrap(box);
  useEffect(() => {
    const previous = document.activeElement as HTMLElement | null;
    const first = box.current?.querySelector<HTMLElement>("[autofocus], input, button.prominent, button");
    first?.focus();
    const key = (e: KeyboardEvent) => { if (e.key === "Escape") { e.preventDefault(); onCancel(); } };
    window.addEventListener("keydown", key);
    return () => { window.removeEventListener("keydown", key); previous?.focus?.(); };
  }, [onCancel]);
  return (
    <div className="dialog-backdrop" onMouseDown={(e) => { if (e.target === e.currentTarget) onCancel(); }}>
      <div className="dialog" role="dialog" aria-modal="true" aria-label={label ?? title} ref={box} style={{ width }}>
        {title && <h2 className={`dialog-title${large ? " large" : ""}`}>{title}</h2>}
        {children}
      </div>
    </div>
  );
}

/** A yes/no question before something that cannot be undone. */
export function Confirm({ title, message, action, cancelLabel, destructive, onConfirm, onCancel }: {
  title: string; message?: string; action: string; cancelLabel?: string; destructive?: boolean; onConfirm(): void; onCancel(): void;
}) {
  return (
    <Dialog title={title} onCancel={onCancel} width={300}>
      {message && <p className="supporting dialog-message">{message}</p>}
      <div className="alert-buttons">
        <button className={destructive ? "destructive" : "prominent"} onClick={onConfirm} autoFocus>{action}</button>
        <button onClick={onCancel}>{cancelLabel ?? "취소"}</button>
      </div>
    </Dialog>
  );
}
