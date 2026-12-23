import type { DayItineraryResult, LibraryResult, MapCollection, TripResult, TripSummary } from "../core/api";

/**
 * The first screen of the last run, kept so the next start can draw it before the core is ready: the open trip, the day
 * last on show with its map, photos and itinerary. It is shown only while the library's files look as they did when it was
 * kept (`stamp`, from the shell), and the core's own answers replace it as soon as they arrive.
 */
export interface FirstScreen {
  version: 1;
  stamp: string;
  library: LibraryResult;
  trips: TripSummary[];
  tripID: string;
  trip: TripResult;
  dayID: string;
  read: [MapCollection, { photos: import("../core/api").DayPhoto[]; untimed?: import("../core/api").DayPhoto[] }, DayItineraryResult];
}

// The same folder is spelled `C:\x\y` on the command line and `C:/x/y` by the core, and Windows does not tell `A` from `a`.
const norm = (path: string) => path.replace(/\\/g, "/").toLowerCase();
const key = (path: string) => `firstScreen.${norm(path)}`;

export function readFirstScreen(path: string): FirstScreen | null {
  try {
    const value = JSON.parse(localStorage.getItem(key(path)) ?? "null") as FirstScreen | null;
    return value?.version === 1 && value.library?.path && norm(value.library.path) === norm(path) ? value : null;
  } catch { return null; }
}

/** The libraries a screen is kept for, newest first: each keeps one (a big day is hundreds of KB), the oldest go first. */
const INDEX = "firstScreen.index";
const KEPT = 3;
function index(): string[] {
  try { const list = JSON.parse(localStorage.getItem(INDEX) ?? "[]"); return Array.isArray(list) ? list.filter((p) => typeof p === "string") : []; } catch { return []; }
}

export function keepFirstScreen(path: string, value: FirstScreen) {
  const list = [norm(path), ...index().filter((p) => p !== norm(path))];
  const kept = new Set(list.slice(0, KEPT).map(key));
  try {
    // Every other kept screen goes: the ones past the newest three and any left by an earlier version.
    for (const k of Object.keys(localStorage)) if (k.startsWith("firstScreen.") && k !== INDEX && !kept.has(k)) localStorage.removeItem(k);
  } catch { /* nothing to clean */ }
  try {
    localStorage.setItem(INDEX, JSON.stringify(list.slice(0, KEPT)));
    localStorage.setItem(key(path), JSON.stringify(value));
  } catch {
    // Out of room: this one is not kept, and neither is an older copy that would go on showing a past day.
    forgetFirstScreen(path);
  }
}

export function forgetFirstScreen(path: string) {
  try {
    localStorage.removeItem(key(path));
    localStorage.setItem(INDEX, JSON.stringify(index().filter((p) => p !== norm(path))));
  } catch { /* nothing kept */ }
}
