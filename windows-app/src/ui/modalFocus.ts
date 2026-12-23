import { useEffect, type RefObject } from "react";

/** A modal sheet keeps the keyboard: Tab goes round inside it and focus never rests on the window behind. */
export function useFocusTrap(box: RefObject<HTMLElement | null>) {
  useEffect(() => {
    // Like Dialog: focus goes into the sheet when it opens and back to where it was when it closes.
    const previous = document.activeElement instanceof HTMLElement ? document.activeElement : null;
    if (box.current && !box.current.contains(document.activeElement)) box.current.querySelector<HTMLElement>("[autofocus], input, button.prominent, button")?.focus();
    const focusable = () => Array.from(box.current?.querySelectorAll<HTMLElement>(
      "a[href],button,input,select,textarea,summary,[tabindex],[contenteditable]") ?? [])
      .filter((e) => !e.matches(":disabled,[tabindex='-1']") && e.getClientRects().length > 0
        // What lies in a closed <details> (other than its summary) cannot take focus, though it still has a box.
        && !e.matches("details:not([open]) > :not(summary), details:not([open]) > :not(summary) *"));
    const key = (e: KeyboardEvent) => {
      if (e.key !== "Tab" || !box.current) return;
      const items = focusable();
      if (!items.length) { e.preventDefault(); return; }
      const at = items.indexOf(document.activeElement as HTMLElement);
      const next = e.shiftKey ? (at <= 0 ? items.length - 1 : at - 1) : (at < 0 || at === items.length - 1 ? 0 : at + 1);
      e.preventDefault(); items[next].focus();
    };
    const strayed = (e: FocusEvent) => { if (box.current && e.target instanceof Node && !box.current.contains(e.target)) focusable()[0]?.focus(); };
    window.addEventListener("keydown", key);
    document.addEventListener("focusin", strayed);
    return () => {
      window.removeEventListener("keydown", key); document.removeEventListener("focusin", strayed);
      if (previous?.isConnected && (!document.activeElement || document.activeElement === document.body)) previous.focus();
    };
  }, [box]);
}
