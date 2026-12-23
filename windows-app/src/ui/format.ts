import { isEnglish, locale } from "../i18n/index";
// Display words, as the Mac app writes them (RecallText, AppLanguage, TripStatistics). Time zones come
// from the core; the screen only formats in the zone it was given.

const grouping = new Intl.NumberFormat(locale);
export const grouped = (n: number) => grouping.format(n);
export const photos = (n: number) => (isEnglish ? (n === 1 ? "1 photo" : `${grouped(n)} photos`) : `${grouped(n)}장`);
export const daysWord = (n: number) => (isEnglish ? (n === 1 ? "1 day" : `${n} days`) : `${n}일`);

function parts(iso: string, zone: string) {
  const f = new Intl.DateTimeFormat("en-US", { timeZone: zone, year: "numeric", month: "numeric", day: "numeric" });
  const p = Object.fromEntries(f.formatToParts(new Date(iso)).map((x) => [x.type, x.value]));
  return { y: Number(p.year), m: Number(p.month), d: Number(p.day) };
}

/** "3.2–3.11", for a row in a list of trips. */
export function shortPeriod(start: string, end: string, zone: string) {
  const a = parts(start, zone), b = parts(end, zone);
  return `${a.m}.${a.d}–${b.m}.${b.d}`;
}

/** The number of calendar days a trip covers in its zone. */
export function dayCount(start: string, end: string, zone: string) {
  const a = parts(start, zone), b = parts(end, zone);
  return Math.round((Date.UTC(b.y, b.m - 1, b.d) - Date.UTC(a.y, a.m - 1, a.d)) / 86_400_000) + 1;
}

/** "3.2–3.11 · 10일 · 1,200장" (SidebarView.tripLine). */
export function tripLine(t: { start: string; end: string; timeZoneID: string; photoCount: number }) {
  return [shortPeriod(t.start, t.end, t.timeZoneID), daysWord(dayCount(t.start, t.end, t.timeZoneID)), photos(t.photoCount)].join(" · ");
}

const weekday = new Intl.DateTimeFormat(locale, { weekday: "short", timeZone: "UTC" });
/** A day in the strip from its civil date ("2024-06-17"): "6.17" and "월" (RecallText.stripDate). */
export function stripDate(civil: string) {
  const [y, m, d] = civil.split("-").map(Number);
  if (!y || !m || !d) return { day: civil.slice(5).replace("-", "."), weekday: "" };
  return { day: `${m}.${d}`, weekday: weekday.format(new Date(Date.UTC(y, m - 1, d))) };
}

/** "2025년 11월 2일 ~ 11월 6일" (RecallText.period); a different year is written out. */
export function period(start: string, end: string, zone: string) {
  const a = parts(start, zone), b = parts(end, zone);
  if (isEnglish) {
    const month = (m: number) => new Date(Date.UTC(2000, m - 1, 1)).toLocaleDateString("en-US", { month: "short", timeZone: "UTC" });
    return `${month(a.m)} ${a.d}, ${a.y} ~ ` + (a.y === b.y ? `${month(b.m)} ${b.d}` : `${month(b.m)} ${b.d}, ${b.y}`);
  }
  return `${a.y}년 ${a.m}월 ${a.d}일 ~ ` + (a.y === b.y ? `${b.m}월 ${b.d}일` : `${b.y}년 ${b.m}월 ${b.d}일`);
}

/** The civil date and clock of an instant in a zone: ["2025-11-02", "08:31:05"]. */
export function zonedParts(iso: string, zone: string): [string, string] {
  const date = new Date(iso);
  const day = date.toLocaleDateString("en-CA", { timeZone: zone });
  const clock = date.toLocaleTimeString("en-GB", { timeZone: zone, hour12: false });
  return [day, clock];
}

/** The instant a civil date and clock name in a zone ("2025-11-02", "08:31:05"), as ISO. */
export function zonedToISO(day: string, clock: string, zone: string): string {
  const [y, mo, d] = day.split("-").map(Number);
  const [h, mi, s = 0] = clock.split(":").map(Number);
  const wanted = Date.UTC(y, mo - 1, d, h, mi, s);
  // The zone's offset at that moment, found by reading the guess back; twice covers a change of offset.
  let guess = wanted;
  for (let i = 0; i < 2; i++) {
    const [gd, gc] = zonedParts(new Date(guess).toISOString(), zone);
    const [gy, gmo, gdd] = gd.split("-").map(Number);
    const [gh, gmi, gs] = gc.split(":").map(Number);
    guess += wanted - Date.UTC(gy, gmo - 1, gdd, gh % 24, gmi, gs);
  }
  return new Date(guess).toISOString();
}

/** The letter a key press stands for, whatever the input language: with the Korean IME on, `key` is a jamo ("ㅋ" for Z) but `code` is still KeyZ. */
export function pressedLetter(e: KeyboardEvent): string {
  if (/^Key[A-Z]$/.test(e.code)) return e.code.slice(3).toLowerCase();
  return e.key.toLowerCase();
}
