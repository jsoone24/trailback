import { useEffect, useState } from "react";
import { isEnglish } from "../i18n";

const pad = (n: number, width: number) => String(n).padStart(width, "0");
const daysIn = (y: number, m: number) => new Date(y, m, 0).getDate();
const parse = (v: string) => { const m = /^(\d{4})-(\d{2})-(\d{2})$/.exec(v); return m ? [Number(m[1]), Number(m[2]), Number(m[3])] : null; };
/** "2025. 11. 3." in Korean, "11/3/2025" in English: the Mac's DatePicker text. */
const show = (v: string) => { const p = parse(v); return !p ? "" : isEnglish ? `${p[1]}/${p[2]}/${p[0]}` : `${p[0]}. ${p[1]}. ${p[2]}.`; };

/**
 * A date as one text field with a stepper, like the Mac's DatePicker (the web view's own date input follows the
 * system locale, which is the C locale on many Linux installs). `value` and `onChange` use "YYYY-MM-DD"; onChange is
 * only called with a complete, real date. The arrows (and ↑↓) move the day.
 */
export function DateField({ value, onChange, label }: { value: string; onChange(value: string): void; label: string }) {
  const [text, setText] = useState(() => show(value));
  useEffect(() => { setText(show(value)); }, [value]);
  const commit = (raw: string) => {
    const n = raw.match(/\d+/g)?.map(Number) ?? [];
    if (n.length !== 3) return false;
    const [y, m, d] = isEnglish ? [n[2], n[0], n[1]] : n;
    if (y < 1000 || y > 9999 || m < 1 || m > 12 || d < 1 || d > daysIn(y, m)) return false;
    onChange(`${pad(y, 4)}-${pad(m, 2)}-${pad(d, 2)}`);
    return true;
  };
  const step = (delta: number) => {
    const p = parse(value); if (!p) return;
    const next = new Date(Date.UTC(p[0], p[1] - 1, p[2] + delta));
    onChange(`${pad(next.getUTCFullYear(), 4)}-${pad(next.getUTCMonth() + 1, 2)}-${pad(next.getUTCDate(), 2)}`);
  };
  return (
    <span className="date-field" role="group" aria-label={label}>
      <input className="date-text" inputMode="numeric" size={11} value={text} aria-label={label}
        onChange={(e) => setText(e.target.value)}
        onBlur={() => { if (!commit(text)) setText(show(value)); }}
        onKeyDown={(e) => {
          if (e.key === "Enter") { e.preventDefault(); if (!commit(text)) setText(show(value)); }
          else if (e.key === "ArrowUp") { e.preventDefault(); step(1); }
          else if (e.key === "ArrowDown") { e.preventDefault(); step(-1); }
        }} />
      <span className="date-stepper">
        <button type="button" tabIndex={-1} aria-label={`${label} 다음 날`} onClick={() => step(1)}><svg width="8" height="5" viewBox="0 0 8 5" fill="none" stroke="currentColor" strokeWidth="1.4" strokeLinecap="round" strokeLinejoin="round" aria-hidden="true"><path d="M1 4l3-3 3 3"/></svg></button>
        <button type="button" tabIndex={-1} aria-label={`${label} 이전 날`} onClick={() => step(-1)}><svg width="8" height="5" viewBox="0 0 8 5" fill="none" stroke="currentColor" strokeWidth="1.4" strokeLinecap="round" strokeLinejoin="round" aria-hidden="true"><path d="M1 1l3 3 3-3"/></svg></button>
      </span>
    </span>
  );
}
