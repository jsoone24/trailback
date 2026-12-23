import { mark } from "./timings";
import { locale } from "../i18n/index";
import { pressedLetter } from "./format";
import { showMenu } from "./ContextMenu";
import { HopEndDialog } from "./HopEndDialog";
import { PlaceStopDialog } from "./PlaceStopDialog";
import { platform } from "../platform";
import { flushSync } from "react-dom";
import { lazy, Suspense, useCallback, useEffect, useLayoutEffect, useMemo, useRef, useState } from "react";
import type { FirstScreen } from "./firstScreenCache";
import type { Core, DayItineraryResult, DayPhoto, DaySummary, EditResult, FollowUp, HopModeEntry, HopModeRaw, ItineraryEntry, JournalChange, MapCollection, PhotoGroup, LandmarkVisit, Suggestion, FoundPlace, PlaceStop, RunOption, LandingGap, ClockDoubt, ScenesStatus, SignSuggestion, TripResult, TripSummary } from "../core/api";
import type { PreviewPhoto } from "../map/PhotoHoverPreview";
import type { PlacePin } from "../map/MapView";
import { CoreError } from "../core/rpc";
import type { Placing, SpanFocus } from "../map/MapView";
// The map code (MapLibre, about 1 MB) loads in the background so the first itinerary row never waits for it.
// The map library (about a third of the page's script) is read after the first rows are up: both maps are drawn only once the day is on show.
const MapViewLazy = lazy(() => import("../map/MapView").then((m) => ({ default: m.MapView })));
/** Where the map will be: it follows the itinerary and the photos, and says so instead of standing empty. */
function MapToCome() {
  return <div className="map-loading supporting" role="status"><div className="spinner" aria-hidden="true" /> 지도를 준비하는 중…</div>;
}
const MapView = (props: React.ComponentProps<typeof MapViewLazy>) => <Suspense fallback={<MapToCome />}><MapViewLazy {...props} /></Suspense>;
import { RouteDrawingPanel, useRouteDrawing } from "../map/RouteDrawing";
import { DayNavigator } from "./DayNavigator";
import { RoadCandidatesBar, RoadEvidenceSheet, useRoadCandidates } from "./RoadCandidates";
import { NotebookGroupChips, useNotebookGroups } from "./NotebookGroups";
const NotebookGroupSheet = lazy(() => import("./NotebookGroupSheet").then((m) => ({ default: m.NotebookGroupSheet })));
import { setAttachmentResolver, setAttachmentOpener } from "./JournalNote";
import { UnplacedPhotos } from "./UnplacedPhotos";
import { DayBlock } from "./DayBlock";
import { DayPhotos } from "./DayPhotos";
import { Itinerary } from "./Itinerary";
import { PhotoPreview } from "./PhotoPreview";
import { Split } from "./Split";
import { daysWord, grouped, period, zonedParts, zonedToISO } from "./format";
import { sendCommand } from "./commands";

/** The map arrangement (ArchiveStore.recallMapModes): the whole trip, the day, or both. */
type MapMode = "overview" | "day" | "both";
const MAP_MODES: { tag: MapMode; title: string }[] = [
  { tag: "overview", title: "전체 지도" }, { tag: "day", title: "하루 지도" }, { tag: "both", title: "함께 보기" },
];
const MAP_MODE_KEY = "recall.map.mode";

type Opening = { state: "opening" } | { state: "failed"; reason: string } | { state: "open"; trip: TripResult };

/** TripWorkspaceView: the map on the left; the day strip and the day's story on the right. */
const undoStacks = new Map<string, (() => Promise<unknown>)[]>();
function undoStackOf(tripID: string) {
  let stack = undoStacks.get(tripID);
  if (!stack) { stack = []; undoStacks.set(tripID, stack); }
  return stack;
}

/** Said when an edit is asked for on the kept screen, before the core has read the trip. */
const STILL_OPENING = "여행을 읽는 중입니다. 잠시 뒤 다시 해 주세요.";

export function TripView({ ghost, onSnapshot, core, tripID, summary, dark, onStatus, onFailure, onOpened, onSettled, onSelectPhoto, onMenuPhotoCount, toolbar, refresh }: {
  /** The first screen kept from the last run, drawn before the core is ready; the core's answers replace it. */
  ghost?: FirstScreen | null;
  /** The day on show was read: what the next start may draw first. */
  onSnapshot?(snapshot: { trip: TripResult; dayID: string; read: [MapCollection, { photos: DayPhoto[]; untimed?: DayPhoto[] }, DayItineraryResult] } | null): void;
  /** Raised when the library changed under the open trip (photos arrived, an import or a job finished): read again in place. */
  refresh?: number;
  /** The Mac toolbar buttons that act on the trip as a whole (TripWorkspaceView.tripToolbar). */
  toolbar?: { analyzing: boolean; needsAnalysis: boolean; busy: boolean; canAnalyze: boolean; canBook: boolean; canEdit: boolean; inspectorShown: boolean; canInspect: boolean };
  core: Core; tripID: string; summary?: TripSummary; dark: boolean; onStatus(text: string): void; /** A failed call: the status line says it and 자세히 opens the alert (ArchiveStore.reportOnStatusLine). */ onFailure(error: unknown): void;
  /** The opened trip's own sidebar row. */
  onOpened?(trip: TripResult): void;
  /** The first day is on show: what the first screen did not need may be asked now. */
  onSettled?(): void;
  /** The selection, for 사진 정보. */
  onSelectPhoto?(id: string | null): void;
  /** How many photos the menu's 선택한 사진 items act on (the selected one, with those picked beside it), for "사진 N장 …". */
  onMenuPhotoCount?(count: number): void;
}) {
  const [mapMode, setMapModeState] = useState<MapMode>(() => (localStorage.getItem(MAP_MODE_KEY) as MapMode) || "overview");
  const setMapMode = (mode: MapMode) => { localStorage.setItem(MAP_MODE_KEY, mode); setMapModeState(mode); };
  const [overview, setOverview] = useState<MapCollection | null>(null);
  const keptShown = useRef(!!ghost);
  // The core has answered trip.open. Until then a kept screen may stand here, and nothing else is asked of the trip: a call
  // sent meanwhile would read the same trip beside the open, or stand in front of it.
  const [answered, setAnswered] = useState(false);
  // What is on show is still the kept screen: it can be read and scrolled, and no edit starts from it.
  const [stale, setStale] = useState(!!ghost);
  const staleRef = useRef(stale); staleRef.current = stale;
  const [opening, setOpening] = useState<Opening>(() => (ghost ? { state: "open", trip: ghost.trip } : { state: "opening" }));
  const [dayID, setDayID] = useState<string | null>(() => ghost?.dayID ?? null);
  const [map, setMap] = useState<MapCollection | null>(() => (ghost ? withPhotoDays(ghost.read[0], ghost.trip.days) : null));
  const [photos, setPhotos] = useState<DayPhoto[]>(() => ghost?.read[1].photos ?? []);
  const [itinerary, setItinerary] = useState<DayItineraryResult | null>(() => ghost?.read[2] ?? null);
  const [itineraryFailed, setItineraryFailed] = useState<string | null>(null);
  const onSnapshotRef = useRef(onSnapshot); onSnapshotRef.current = onSnapshot;
  const itineraryRef = useRef(itinerary);
  itineraryRef.current = itinerary;
  const [selectedPhotoID, setSelectedPhotoIDState] = useState<string | null>(null);
  const selectionListener = useRef(onSelectPhoto);
  selectionListener.current = onSelectPhoto;
  /** The photos 여행 > 선택한 사진 acts on (RecallPhotoMenuTarget.acting); set where the picks are known. */
  const actingRef = useRef<string[]>([]);
  const countListener = useRef(onMenuPhotoCount);
  countListener.current = onMenuPhotoCount;
  // Choosing a photo ends the selection of a move: the menu bar acts on one or the other (ArchiveStore.selectedPhotoID).
  const setSelectedPhotoID = useCallback((id: string | null) => { setSelectedPhotoIDState(id); if (id) setSelectedHop(null); selectionListener.current?.(id); }, []);
  const [previewing, setPreviewing] = useState<DayPhoto | null>(null);
  const [attachmentView, setAttachmentView] = useState<{ path: string; label: string } | null>(null);
  useEffect(() => { setAttachmentOpener((path, label) => setAttachmentView({ path, label: label || "첨부 사진" })); return () => setAttachmentOpener(null); }, []);
  // A hop's stretch asked for on the maps (store.showSpanOnMap); it belongs to the day it was asked on.
  const [spanFocus, setSpanFocus] = useState<SpanFocus | null>(null);
  // 여행 > 선택한 이동: the hop last chosen on a map or in the itinerary, and what its menu items may do.
  const [doubts, setDoubts] = useState<ClockDoubt[]>([]);
  const [scenes, setScenes] = useState<ScenesStatus | null>(null);
  const [untimed, setUntimed] = useState<DayPhoto[]>(() => ghost?.read[1].untimed ?? []);
  const [selectedHop, setSelectedHop] = useState<ItineraryEntry | null>(null);
  const showHop = useCallback((entry: ItineraryEntry) => {
    setSelectedHop(entry);
    setSpanFocus({ start: entry.start, end: entry.end, token: Date.now() });
  }, []);
  useEffect(() => { setSpanFocus(null); setSelectedHop(null); }, [dayID]);
  useEffect(() => {
    window.dispatchEvent(new CustomEvent("trailback:hop", { detail: selectedHop?.hop
      ? { has: true, reverts: !!selectedHop.hop.reverts, mode: selectedHop.hop.other ? "other" : selectedHop.hop.mode ?? null } : { has: false } }));
    return () => { window.dispatchEvent(new CustomEvent("trailback:hop", { detail: { has: false } })); };
  }, [selectedHop]);
  // 표시할 일차 고르기: the days the whole-trip map gathers, kept per trip (RecallMapPresentation.dayFilters).
  const daysKey = `recall.overview.days.${tripID}`;
  const [includedDays, setIncludedDaysState] = useState<number[] | null>(() => readDays(localStorage.getItem(daysKey)));
  useEffect(() => setIncludedDaysState(readDays(localStorage.getItem(daysKey))), [daysKey]);
  const setIncludedDays = useCallback((days: number[] | null) => {
    if (days) localStorage.setItem(daysKey, JSON.stringify(days)); else localStorage.removeItem(daysKey);
    setIncludedDaysState(days);
  }, [daysKey]);
  const gathered = useMemo(() => !overview || !includedDays ? overview : {
    type: "FeatureCollection" as const,
    features: overview.features.filter((f) => {
      const day = (f.properties as { day?: number } | null)?.day;
      return typeof day !== "number" || includedDays.includes(day);
    }),
  } as MapCollection, [overview, includedDays]);
  // A line clicked on a map: its day opens and the itinerary shows the hop (else the photos) it stands
  // for, lit for a moment (ArchiveStore.requestItineraryReveal, RecallItineraryState.light).
  const [reveal, setReveal] = useState<{ start: number; end: number; movementID?: string } | null>(null);
  const [litRow, setLitRow] = useState<string | null>(null);
  const [attempt, setAttempt] = useState(0);
  // Bumped when a memo is added, moved or removed: the day's itinerary is read again.
  const [itineraryRevision, setItineraryRevision] = useState(0);
  // An edit (a memo, a move) or a change under the trip alters the day before it is read again: nothing is kept until it is.
  useEffect(() => { if (itineraryRevision > 0) onSnapshotRef.current?.(null); }, [itineraryRevision]);
  useEffect(() => { if (refresh) onSnapshotRef.current?.(null); }, [refresh]);
  // The revision a lines-ready (or a background road pass) made: nothing else changed with it.
  const [linesTick, setLinesTick] = useState(0);
  const linesSeen = useRef(0);
  const [draftNote, setDraftNote] = useState<DraftNote | null>(null);

  // What the first screen does not need (the clock doubts, the roads to choose from, 쉴 때 사진 읽기's state, the roads of
  // saved moves) is asked once the day in hand is on show, or after 6 s: the core answers one call after the other, so
  // these stood between trip.open and the first day.
  const [settled, setSettled] = useState(false);
  // Whether a day has been on show yet: only the first one is shown before its map is here (a later day changes with its map).
  const firstShown = useRef(false);
  const settledWhenShown = useRef<(() => void) | null>(null);
  const onSettledRef = useRef(onSettled); onSettledRef.current = onSettled;
  settledWhenShown.current = () => { setSettled(true); onSettledRef.current?.(); };
  useEffect(() => {
    setSettled(false); firstShown.current = false;
    // Counted from the core's answer: on a slow drive trip.open takes longer than this, and what the first screen does not
    // need was then read from the same drive at the same time.
    if (ghost || !answered) return;
    const timer = window.setTimeout(() => setSettled(true), 6000);
    return () => window.clearTimeout(timer);
  }, [tripID, !!ghost, answered]);
  useEffect(() => {
    if (ghost) return;
    let live = true;
    // The first screen kept from the last run is still up when the core's answer is yet to come: it stays until it is replaced.
    const kept = keptShown.current; keptShown.current = false;
    if (!kept) { setOpening({ state: "opening" }); setMap(null); setOverview(null); setPhotos([]); setStale(false); } setSelectedPhotoID(null);
    setAnswered(false);
    core.openTrip(tripID, true).then(async (trip) => {
      if (!live) return;
      setOpening({ state: "open", trip }); setAnswered(true);
      // Counts alone tell the trips apart in the log, without a name.
      mark(`trip opened (${trip.days.length} days, ${trip.days.reduce((n, d) => n + d.photoCount, 0)} photos)`);
      onOpened?.(trip);
      // Reopen on the day last shown for this trip, as the Mac app does.
      const remembered = localStorage.getItem(`trip.day.${tripID}`);
      const first = trip.days.find((d) => d.id === remembered) ?? trip.days.find((d) => d.photoCount > 0) ?? trip.days[0];
      // A day chosen on the kept screen while the core was reading stays the day in hand.
      setDayID((id) => (kept && id && trip.days.some((d) => d.id === id) ? id : first?.id ?? null));
      onStatus(trip.warnings[0] ?? "");
    }).catch((error) => { if (live) { setOpening({ state: "failed", reason: error.message }); onSettledRef.current?.(); } });
    return () => { live = false; };
  }, [core, tripID, attempt, onStatus, !!ghost]);

  const openDays = useRef<Parameters<typeof withPhotoDays>[1] | null>(null);
  // The lines the core drew behind a quick open (rail, ship, flight, estimated places) are ready: the whole-trip map
  // and the day are read again.
  useEffect(() => {
    const redraw = () => {
      setLinesTick((n) => n + 1);
      void core.tripMap(tripID).then((whole) => { if (openDays.current) setOverview(withPhotoDays(whole, openDays.current)); mark("whole-trip lines drawn again"); }).catch(() => {});
    };
    // A background road pass the app started ended: the lines are drawn again, the trip is not read again.
    window.addEventListener("trailback:lines", redraw);
    const off = core.onTripLinesReady((d) => {
      if (d.tripID !== tripID) return;
      mark("trip lines ready");
      (window as unknown as { __trailbackLinesReady?: string }).__trailbackLinesReady = d.tripID; // read by the e2e checks
      redraw();
    });
    return () => { window.removeEventListener("trailback:lines", redraw); off(); };
  }, [core, tripID]);

  // The library changed under the open trip: the trip, its map and the day are read again where they stand, with no
  // reopening (the Mac's workspace updates in place), so the scroll, the selection and the day in hand stay.
  const refreshed = useRef(refresh);
  const onOpenedRef = useRef(onOpened);
  onOpenedRef.current = onOpened;
  useEffect(() => {
    if (refresh === refreshed.current) return;
    refreshed.current = refresh;
    let live = true;
    // The lines are drawn behind the answer, as on opening (`trip.linesReady`): after 길찾기 a whole read of a large trip
    // took over a minute, and everything on the screen waited for it.
    core.openTrip(tripID, true).then(async (fresh) => {
      if (!live) return;
      setOpening((o) => (o.state === "open" ? { state: "open", trip: fresh } : o));
      setDayID((id) => (id && fresh.days.some((d) => d.id === id) ? id : (fresh.days.find((d) => d.photoCount > 0) ?? fresh.days[0])?.id ?? null));
      setItineraryRevision((n) => n + 1);
      onOpenedRef.current?.(fresh);
      const whole = await core.tripMap(tripID);
      if (live) setOverview(withPhotoDays(whole, fresh.days));
    }).catch(() => { if (live) setItineraryRevision((n) => n + 1); });
    return () => { live = false; };
  }, [refresh, core, tripID]);

  const trip = opening.state === "open" ? opening.trip : null;
  openDays.current = trip?.days ?? null;
  const day = trip?.days.find((d) => d.id === dayID);
  const notebookGroups = useNotebookGroups(core, tripID, selectedPhotoID, itineraryRevision);
  const [openGroup, setOpenGroup] = useState<import("../core/api").NotebookGroup | null>(null);
  // What the first screen does not need (the doubts, suggestions, road candidates, names, visits, day modes, route follow-up) is
  // asked once the whole-trip map has arrived, or after 2.5 s: the core answers one call after the other, and these ten calls
  // stood in front of the next day's rows and the photos (on a big library they took about 2 s together).
  const [secondary, setSecondary] = useState(false);
  useEffect(() => {
    if (!settled) { setSecondary(false); return; }
    const timer = window.setTimeout(() => setSecondary(true), 2500);
    return () => window.clearTimeout(timer);
  }, [settled, tripID]);
  useEffect(() => { if (settled && overview) setSecondary(true); }, [settled, overview]);
  // The whole-trip map follows the first day on show.
  useEffect(() => {
    if (!settled || !trip) return;
    let live = true;
    core.tripMap(tripID).then((whole) => { if (live) setOverview((o) => o ?? withPhotoDays(whole, trip.days)); }).catch(() => {});
    return () => { live = false; };
  }, [core, tripID, settled, !!trip]);
  useEffect(() => {
    if (!secondary || !core.supports("route.followMissing")) return;
    void core.followMissingRoads(tripID).catch(() => {});
  }, [core, tripID, secondary]);
  useEffect(() => {
    if (!secondary || !core.supports("clock.doubts")) return;
    let live = true;
    core.clockDoubts(tripID).then((d) => { if (live) setDoubts(d); }).catch(() => {});
    return () => { live = false; };
  }, [core, tripID, itineraryRevision, secondary]);
  const road = useRoadCandidates(core, tripID, dayID ?? undefined, itineraryRevision, onStatus, secondary);

  // A day's map, photos and itinerary, kept for the neighbours: the days either side are read once the shown one is
  // here, so the next/previous day (or a scroll past the end) shows at once. The key carries the revision, so any
  // edit leaves the old answers unused.
  const lastRows = useRef(new Map<string, DayItineraryResult>(ghost ? [[ghost.dayID, ghost.read[2]]] : []));
  const lastReads = useRef(new Map<string, [MapCollection, Awaited<ReturnType<typeof core.dayPhotos>>, DayItineraryResult | null]>(ghost ? [[ghost.dayID, ghost.read as [MapCollection, Awaited<ReturnType<typeof core.dayPhotos>>, DayItineraryResult | null]]] : []));
  type DayRead = [MapCollection, Awaited<ReturnType<typeof core.dayPhotos>>, DayItineraryResult | null];
  type Early = { early?: Promise<[DayRead[1], DayRead[2]]>; map?: Promise<MapCollection> };
  const dayCache = useRef(new Map<string, { at: number; read: Promise<DayRead> }>());
  // `maxAge`: an answer older than this is read again. Some edits do not raise the revision, so the day in hand never
  // takes an answer more than a moment old; the days read ahead may be older.
  // Only the day in hand and the ones beside it are wanted. The day in hand is asked at once; the others queue behind it,
  // one at a time, and a queued read of a day that is no longer beside the one in hand is dropped before it is sent
  // (the core answers one call after the other, so a long queue of old days would make the next click wait for them).
  const wanted = useRef(new Set<string>());
  const wantedDay = useRef<string | null>(null);
  const activeRead = useRef<Promise<unknown>>(Promise.resolve());
  {
    const at = trip ? trip.days.findIndex((d) => d.id === dayID) : -1;
    wantedDay.current = dayID;
    wanted.current = new Set(at < 0 || !trip ? [] : [trip.days[at - 1]?.id, dayID, trip.days[at + 1]?.id].filter((x): x is string => !!x));
  }
  const readDay = useCallback((id: string, maxAge = 30000): Promise<DayRead> => {
    // The first screen kept from the last run answers for its own day; no other day is asked of a core that is not ready.
    // Nor of one still reading the trip.
    if (ghost || !answered) { const kept = lastReads.current.get(id); return kept ? Promise.resolve(kept) : new Promise<DayRead>(() => {}); }
    const key = `${tripID}:${id}:${itineraryRevision}`;
    const found = dayCache.current.get(key);
    let hit = found && Date.now() - found.at <= maxAge ? found.read : undefined;
    if (!hit) {
      for (const k of [...dayCache.current.keys()]) if (!k.endsWith(`:${itineraryRevision}`)) dayCache.current.delete(k);
      // Sent in the order the screen needs them (the itinerary first, then the photos, then the day's map): the core answers
      // one call after the other.
      const send = () => { const rows = core.supports("day.itinerary") ? core.dayItinerary(tripID, id) : Promise.resolve(null); const photos = core.dayPhotos(tripID, id); const map = core.tripMap(tripID, id); const all = Promise.all([map, photos, rows]) as Promise<DayRead> & Early;
        // The rows and the photos make the first screen; the day's map comes in when it comes (the core answers one call after the other).
        all.early = Promise.all([photos, rows]); all.map = map; return all; };
      if (id === wantedDay.current) { hit = send(); activeRead.current = hit.catch(() => undefined); }
      else {
        // 60 ms first: the day in hand is sent 30 ms after it is chosen, and this one must find it already in line.
                const waiting = new Promise((r) => setTimeout(r, 60)).then(() => Promise.all([activeRead.current])).then(() => {
          if (!wanted.current.has(id)) throw new Error("not beside the day in hand any more");
          return send();
        });
        hit = waiting;
      }
      void hit.then((read) => { if (read[2]) lastRows.current.set(id, read[2]); lastReads.current.set(id, read); }).catch(() => {});
      dayCache.current.set(key, { at: Date.now(), read: hit });
      hit.catch(() => dayCache.current.delete(key));
    }
    return hit;
  }, [core, tripID, itineraryRevision, ghost, answered]);
  useEffect(() => {
    if (!trip || !dayID || ghost || !answered) return;
    let live = true;
    localStorage.setItem(`trip.day.${tripID}`, dayID);
    // Lines ready (trip.linesReady): the day in hand is read again, at once; the other days keep what they were read with
    // (they are read again when they come to hand), so a quick open does not read every day twice.
    const fresh = linesSeen.current !== linesTick; linesSeen.current = linesTick;
    // A moment's wait before the call goes out: the day in hand can change again at once (the trip's refresh, the list
    // settling), and a call for a day that is already gone would stand in front of the right one (the core answers one
    // call after the other).
    const apply = (collection: MapCollection | null, result: DayRead[1], rows: DayRead[2]) => {
      if (!live) return;
      if (rows) lastRows.current.set(dayID, rows);
      if (rows && collection) onSnapshotRef.current?.({ trip, dayID, read: [collection, result, rows] });
      if (collection) setMap(withPhotoDays(collection, trip.days));
      setPhotos(result.photos);
      setUntimed(result.untimed ?? []);
      setItinerary(rows); setItineraryFailed(null); setStale(false);
      const first = !firstShown.current; firstShown.current = true;
      mark(`${first ? "first day" : "day"} shown (${result.photos.length} photos)`);
      // The first day: what the screen does not need waits until the days beside it are read too (the core answers one call
      // after the other, and these calls stood in front of them); the others are asked at once.
      let settledOnce = !first;
      const settle = () => { if (settledOnce) return; settledOnce = true; mark("trip settled (spinner gone)"); settledWhenShown.current?.(); };
      if (first) window.setTimeout(settle, 2500); else settle();
      // Then the days either side, quietly, once the day in hand has been on show for a moment.
      const at = trip.days.findIndex((d) => d.id === dayID);
      window.setTimeout(() => {
        if (wantedDay.current !== dayID) { settle(); return; }
        void Promise.allSettled([trip.days[at + 1], trip.days[at - 1]].filter(Boolean).map((near) => readDay(near.id))).then(settle);
      }, 400);
    };
    const start = window.setTimeout(() => {
      const read = readDay(dayID, fresh ? 0 : 1500) as Promise<DayRead> & Early;
      // The rows and photos show as soon as they are here; the day's map follows. A read made ahead (a neighbour day) has no
      // such split and shows whole, as before.
      const shown = read.early && read.map && !firstShown.current
        ? read.early.then(([result, rows]) => { apply(null, result, rows); void read.map!.then((collection) => { if (!live) return; setMap(withPhotoDays(collection, trip.days)); if (rows) onSnapshotRef.current?.({ trip, dayID, read: [collection, result, rows] }); }).catch(() => {}); })
        : read.then(([collection, result, rows]) => apply(collection, result, rows));
      shown.catch((error) => { if (live) { onFailure(error); setItineraryFailed(dayID); } });
    }, 30);
    // The timer for the neighbours is left to run: the effect runs again whenever the lines or the trip change, and clearing
    // it there meant the neighbours were never read (it checks that the day in hand is still this one).
    return () => { live = false; window.clearTimeout(start); };
  }, [core, trip, tripID, dayID, onStatus, readDay, linesTick, !!ghost, answered]);
  // The days make one list (RecallVerticalTimelineView): the one in hand is drawn in full, the near ones as they were read,
  // the far ones as blocks. The day at the top of the list is the day in hand: once the scroll settles, the map and the day
  // strip follow it. A day chosen elsewhere (the strip, the map, a menu) is scrolled to.
  const storyRef = useRef<HTMLDivElement | null>(null);
  const [storyEl, setStoryEl] = useState<HTMLDivElement | null>(null);
  // One function for the life of the view: a new one each render would be called with null and then the element again.
  const storyRefCallback = useCallback((el: HTMLDivElement | null) => { storyRef.current = el; if (el) setStoryEl(el); }, []);
  const heights = useRef(new Map<string, number>()).current;
  const scrollOwner = useRef<"list" | "other">("other");
  const quiet = useRef(0);
  const sectionOf = (box: HTMLElement, id: string) => box.querySelector<HTMLElement>(`[data-day-section="${CSS.escape(id)}"]`);
  const activate = useCallback((id: string, photoID?: string) => {
    const { trip: t, dayID: here } = dayShownRef.current;
    if (id === here) { if (photoID) setSelectedPhotoID(photoID); return; }
    const box = storyRef.current;
    const topOf = () => { const el = box && sectionOf(box, id); return el && box ? el.getBoundingClientRect().top - box.getBoundingClientRect().top : null; };
    const before = topOf();
    scrollOwner.current = "list";
    if (photoID) pendingPhoto.current = photoID;
    // At once, with what was read for the day, so the block's height barely changes; then the list is put back so the day
    // stands where it stood (done in the same turn, so the owner's scrolling cannot come between).
    const seeded = lastReads.current.get(id);
    flushSync(() => {
      setDayID(id);
      if (seeded && t) { setMap(withPhotoDays(seeded[0], t.days)); setPhotos(seeded[1].photos); setUntimed(seeded[1].untimed ?? []); setItinerary(seeded[2]); }
    });
    const after = topOf();
    if (box && before !== null && after !== null) box.scrollTop += after - before;
    quiet.current = Date.now() + 600;
  }, []);
  const anchor = useRef<{ id: string; top: number } | null>(null);
  // A block above the day in hand changed height (its rows arrived): the list moves by as much, so what is on screen stays.
  const keepPlace = useCallback((id: string, before: number, after: number) => {
    const { trip: t, dayID: here } = dayShownRef.current, box = storyRef.current;
    if (!t || !box || !here || Date.now() < quiet.current) return;
    if (t.days.findIndex((d) => d.id === id) < t.days.findIndex((d) => d.id === here)) box.scrollTop += after - before;
  }, []);
  const dayShownRef = useRef({ trip, dayID });
  dayShownRef.current = { trip, dayID };
  useEffect(() => {
    const box = storyEl;
    if (!box) return;
    let timer = 0;
    // The day in hand follows the list only while the owner moves it (wheel, touch, keys, the scroll bar). The list also
    // moves by itself: it is put back as rows arrive above the day (keepPlace), and a day chosen elsewhere is scrolled to.
    // Those moves must not pick another day: on a slow open the first rows arriving made the day before the one opened
    // the "day in hand", and the list then read the days again.
    let userAt = 0, pointerDown = false;
    const byUser = () => { userAt = Date.now(); };
    const down = () => { pointerDown = true; byUser(); };
    const up = () => { pointerDown = false; byUser(); };
    // A scroll is the owner's while a button is down, right after a turn of the wheel or a key, and as long as the list runs on
    // from there without a stop (a flick, a smooth scroll). A scroll that starts later is the list's own: rows of a slow drive
    // arriving a second after the last day was reached put its end out of view, and the day before was taken up again.
    let ownedAt = 0;
    const owns = () => { const now = Date.now(); return pointerDown || now - userAt < 250 || (now - userAt < 1200 && now - ownedAt < 120); };
    const settle = () => {
      if (Date.now() < quiet.current) return;
      const { trip: t, dayID: id } = dayShownRef.current;
      if (!t) return;
      const line = box.getBoundingClientRect().top + 72;
      const all = [...box.querySelectorAll<HTMLElement>("[data-day-section]")];
      // At the very end of the list the last day is the one in hand, however short it is.
      const atEnd = box.scrollTop > 0 && box.scrollTop + box.clientHeight >= box.scrollHeight - 2;
      const at = (atEnd ? all[all.length - 1] : all.find((el) => {
        const r = el.getBoundingClientRect();
        return r.top <= line && r.bottom > line;
      }))?.dataset.daySection;
      if (at && at !== id) activate(at);
    };
    let ran = 0;
    // At most every 150 ms while the list moves, and once more when it stops.
    const onScroll = () => {
      if (!owns()) return;
      ownedAt = Date.now();
      window.clearTimeout(timer);
      if (Date.now() - ran > 150) { ran = Date.now(); settle(); }
      timer = window.setTimeout(() => { ran = Date.now(); settle(); }, 150);
    };
    box.addEventListener("scroll", onScroll, { passive: true });
    box.addEventListener("wheel", byUser, { passive: true });
    box.addEventListener("touchmove", byUser, { passive: true });
    box.addEventListener("keydown", byUser);
    box.addEventListener("pointerdown", down);
    window.addEventListener("pointerup", up);
    return () => {
      window.clearTimeout(timer); box.removeEventListener("scroll", onScroll);
      box.removeEventListener("wheel", byUser); box.removeEventListener("touchmove", byUser); box.removeEventListener("keydown", byUser);
      box.removeEventListener("pointerdown", down); window.removeEventListener("pointerup", up);
    };
  }, [activate, storyEl]);
  useEffect(() => {
    if (!storyEl || !dayID || typeof ResizeObserver === "undefined") return;
    const el = sectionOf(storyEl, dayID);
    if (!el) return;
    const watch = new ResizeObserver(() => heights.set(dayID, el.offsetHeight));
    watch.observe(el);
    return () => watch.disconnect();
  }, [storyEl, dayID, heights, !!itinerary]);
  // Keeps the day the list handed over to where it stood; or, for a day chosen elsewhere, brings it to the top.
  useLayoutEffect(() => {
    const box = storyRef.current;
    if (!box || !dayID) return;
    const section = sectionOf(box, dayID);
    if (!section) return;
    const top = section.getBoundingClientRect().top - box.getBoundingClientRect().top;
    if (scrollOwner.current !== "list") box.scrollTop += top;
    quiet.current = Date.now() + 600;
    scrollOwner.current = "other";
    anchor.current = null;
  }, [dayID]);
  // 쉴 때 사진 읽기: its switch, and the line it keeps while reading; photos read and put to use refresh the views.
  useEffect(() => {
    if (!secondary || !core.supports("scenes.status")) return;
    let live = true;
    core.scenesStatus().then((s) => { if (live) setScenes(s); }).catch(() => {});
    const off = core.onScenesActivity((a) => {
      if (a.tripID && a.tripID !== tripID) return;
      setScenes((s) => (s ? { ...s, activity: a.activity, paused: a.paused, running: a.activity !== "" } : s));
      if (a.notice) onStatus(a.notice);
      if (a.applied) setItineraryRevision((n) => n + 1);
    });
    return () => { live = false; off(); };
  }, [core, tripID, onStatus, secondary]);
  // The status line (ArchiveStatusView) shows the reading and its 일시정지 / 다시 시작.
  useEffect(() => {
    window.dispatchEvent(new CustomEvent("trailback:scenes", { detail: scenes }));
    return () => { window.dispatchEvent(new CustomEvent("trailback:scenes", { detail: null })); };
  }, [scenes]);
  const toggleIdle = () => {
    if (!scenes) return;
    const on = !(scenes.idleReading && scenes.sceneReading);
    core.scenesSetIdle(on).then((s) => { setScenes(s); if (s.notice) onStatus(s.notice); }).catch((e) => onFailure(e));
  };
  // A new day starts with nothing selected and no itinerary shown until it arrives.
  // A photo chosen on another day (이 근처 사진 보기) stays chosen once its day is shown.
  const pendingPhoto = useRef<string | null>(null);
  useEffect(() => {
    setSelectedPhotoID(pendingPhoto.current); pendingPhoto.current = null;
    setItinerary(dayID ? (lastRows.current.get(dayID) ?? null) : null); setDraftNote(null); revision.current = undefined;
  }, [dayID, setSelectedPhotoID]);

  // The day's journal revision: every change names the one it was made on, and answers the new one.
  const revision = useRef<string | undefined>(undefined);
  // Taken from each itinerary as it is read; the changes made since keep it current in between.
  useEffect(() => { if (itinerary?.journal?.revisionID) revision.current = itinerary.journal.revisionID; }, [itinerary]);
  // One change at a time, in order, so a first save and the next do not both make a memo.
  const queue = useRef<Promise<unknown>>(Promise.resolve());
  // A memo written or taken away: the itinerary again, and the trip's 일기 n/m count with it.
  const reload = useCallback(() => {
    setItineraryRevision((n) => n + 1);
    core.currentTrip(tripID).then((fresh) => setOpening((o) => (o.state === "open" ? { state: "open", trip: { ...o.trip,
      writtenDays: fresh.writtenDays, writableDays: fresh.writableDays, days: o.trip.days.map((d) => ({ ...d, journal: fresh.days.find((f) => f.id === d.id)?.journal ?? d.journal })) } } : o)))
      .catch((e) => onFailure(e));
  }, [core, tripID]);
  const journalCall = useCallback(<T extends JournalChange>(call: (expected?: string) => Promise<T>) => {
    if (staleRef.current) { onStatus(STILL_OPENING); return Promise.resolve(null); }
    const run = queue.current.then(() => call(revision.current)).then((change) => {
      revision.current = change.revisionID;
      return change;
    }).catch((e) => {
      const kind = e instanceof CoreError ? e.kind : "";
      if (kind === "changed") { onStatus("이날의 일기가 다른 곳에서 바뀌어 다시 읽었습니다."); setDraftNote(null); reload(); }
      else onFailure(e);
      return null;
    });
    queue.current = run;
    return run;
  }, [onStatus, reload]);

  // A memo begun with 일기 쓰기 is kept here until it holds a word: the Mac never saves an empty new memo.
  const draftRef = useRef(draftNote);
  draftRef.current = draftNote;
  useEffect(() => { setAttachmentResolver((id) => core.supports("journal.attachment") ? core.journalAttachment(id).catch(() => null) : Promise.resolve(null)); }, [core]);
  const notes = trip && dayID && itinerary?.canWrite && core.supports("journal.setText") ? {
    save: async (cellID: string, text: string) => {
      const draft = draftRef.current;
      if (cellID === DRAFT_NOTE && draft) {
        if (!draft.cellID) {
          if (!/[\p{L}\p{N}]/u.test(text)) return;
          const made = await journalCall((expected) => core.journalInsert({ tripID, day: dayID, beforePhotoID: draft.beforePhotoID, text, expectedRevisionID: expected }));
          if (made?.cellID && draftRef.current === draft) setDraftNote({ ...draft, cellID: made.cellID });
          return;
        }
        cellID = draft.cellID;
      }
      return (await journalCall((expected) => core.journalSetText({ tripID, day: dayID, cellID, text, expectedRevisionID: expected }))) !== null;
    },
    attach: core.supports("journal.attach") ? async (dropped?: string[], pasted?: File[]) => {
      // A refused file or a core that stops mid-way says so on the status line; the memo stays as it was.
      const attachFiles = async (files: string[]) => {
        try {
          const result = await core.journalAttach({ files });
          if (result.errors.length) onStatus(result.errors.join(" · "));
          return result.markdown;
        } catch (e) { onFailure(e); return []; }
      };
      if (dropped?.length) return attachFiles(dropped);
      if (pasted?.length) {
        try {
          const blobs = await Promise.all(pasted.map(async (f) => {
            const bytes = new Uint8Array(await f.arrayBuffer()); let bin = "";
            for (let i = 0; i < bytes.length; i += 0x8000) bin += String.fromCharCode(...bytes.subarray(i, i + 0x8000));
            const dot = f.name.lastIndexOf(".");
            return { base64: btoa(bin), ext: dot > 0 ? f.name.slice(dot + 1).toLowerCase() : (f.type.split("/")[1] ?? "png"), name: f.name || undefined };
          }));
          const result = await core.journalAttach({ blobs });
          if (result.errors.length) onStatus(result.errors.join(" · "));
          return result.markdown;
        } catch (e) { onFailure(e); return []; }
      }
      const path = await platform.pickFile({ title: "사진·파일 넣기", message: "메모에 넣을 사진이나 문서를 고르세요. 원본은 그대로 두고 복사해 보관합니다.", saves: false,
        extensions: ["png", "jpg", "jpeg", "heic", "heif", "tif", "tiff", "gif", "webp", "bmp", "pdf", "txt", "md", "rtf", "csv", "json", "docx", "xlsx", "pptx", "hwp", "hwpx", "gpx", "kml", "zip"] });
      if (!path) return [];
      return attachFiles([path]);
    } : undefined,
    move: (cellID: string, by: number) => {
      void journalCall((expected) => core.journalMove({ tripID, day: dayID, cellID, by, expectedRevisionID: expected })).then(reload);
    },
    remove: (cellID: string) => {
      const draft = draftRef.current;
      if (cellID === DRAFT_NOTE) {
        setDraftNote(null);
        if (!draft?.cellID) return;
        cellID = draft.cellID;
      }
      void journalCall((expected) => core.journalRemove({ tripID, day: dayID, cellID, expectedRevisionID: expected })).then(reload);
    },
    /** Left with words in it: the new memo is read back as one of the day's own. */
    done: (cellID: string) => {
      if (cellID !== DRAFT_NOTE) return;
      void queue.current.then(() => { setDraftNote(null); reload(); });
    },
  } : undefined;
  const entries = itinerary ? withDraftNote(itinerary.entries, draftNote) : [];

  const selectDay = useCallback((d: DaySummary) => setDayID(d.id), []);
  const selectDayNumber = useCallback((n: number) => {
    const target = trip?.days.find((d) => d.number === n);
    if (target) setDayID(target.id);
  }, [trip]);
  const revealLine = useCallback((line: { start: string; end: string; day?: number; movementID?: string }) => {
    const start = Date.parse(line.start), end = Math.max(start, Date.parse(line.end));
    const middle = start + (end - start) / 2;
    const target = trip?.days.find((d) => Date.parse(d.start) <= middle && middle < Date.parse(d.end))
      ?? trip?.days.find((d) => d.number === line.day);
    if (!target) return;
    // The menu bar acts on the move now, not on the photo chosen before.
    setSelectedPhotoID(null);
    if (target.id !== dayID) setDayID(target.id);
    setReveal({ start, end, movementID: line.movementID });
  }, [trip, dayID]);
  useEffect(() => {
    if (!reveal || !itinerary) return;
    const row = revealedRow(itinerary.entries, reveal);
    setReveal(null);
    if (!row) return;
    setLitRow(row);
    requestAnimationFrame(() => document.querySelector(`[data-row="${CSS.escape(row)}"]`)?.scrollIntoView({ block: "nearest", behavior: "smooth" }));
    const timer = window.setTimeout(() => setLitRow((r) => (r === row ? null : r)), 2500);
    return () => window.clearTimeout(timer);
  }, [reveal, itinerary]);
  // The hop's mode menu (hop.setMode): saved at once, the itinerary and both maps read again (a walk,
  // drive or ride gets its road in the same call). Ctrl+Z saves the choice before it again.
  // Ctrl+Z: the last mode choice or photo edit taken back, newest first.
  // Kept per trip outside the component: the screen is made again when route work ends, Ctrl+Z must still reach the edit.
  const undoStack = useRef<(() => Promise<unknown>)[]>(undoStackOf(tripID));
  const setHopMode = useCallback(async (movementID: string, mode?: HopModeRaw, name?: string, reverting?: boolean) => {
    if (staleRef.current) { onStatus(STILL_OPENING); return null; }
    try {
      const result = await core.setHopMode({ tripID, movementID, mode, name: mode === "Unknown" ? name : undefined, reverting });
      onStatus(result.status);
      setItineraryRevision((n) => n + 1);
      core.tripMap(tripID).then((whole) => setOverview(trip ? withPhotoDays(whole, trip.days) : whole)).catch((e) => onFailure(e));
      return result;
    } catch (e) { onFailure(e); return null; }
  }, [core, tripID, trip, onStatus]);
  const chooseHopMode = useCallback(async (entry: ItineraryEntry, mode?: HopModeRaw, name?: string) => {
    const movementID = entry.hop?.movementID;
    if (!movementID) return;
    const result = await setHopMode(movementID, mode, name);
    if (!result) return;
    const previous: HopModeEntry | null = result.history.at(-2) ?? null;
    undoStack.current.push(() => setHopMode(result.movementID, previous?.mode ?? undefined, previous?.name ?? undefined, !previous));
  }, [setHopMode]);
  // Questions after an edit (묶음 합치기, a time change), each under the photo or block it is about.
  const [followUps, setFollowUps] = useState<(FollowUp & { undoToken?: string })[]>([]);
  useEffect(() => { setFollowUps([]); }, [dayID]);
  // A photo edit (photo.setTime, …): its status, then the itinerary again; the route work that follows
  // comes as a job of its own, whose end reads the trip again. Ctrl+Z passes its token to edit.undo.
  const photoEdit = useCallback(async (call: () => Promise<EditResult>) => {
    if (staleRef.current) { onStatus(STILL_OPENING); return; }
    try {
      const result = await call();
      if (result.status) onStatus(result.status);
      if (result.notice) onStatus(result.notice);
      setItineraryRevision((n) => n + 1);
      const token = result.undoToken ?? undefined;
      if (result.followUps?.length) setFollowUps((f) => [...f, ...result.followUps!.map((q) => ({ ...q, undoToken: token }))]);
      if (token) undoStack.current.push(() => {
        setFollowUps((f) => f.filter((q) => q.undoToken !== token));
        return photoEdit(() => core.undoEdit(token));
      });
      return result;
    } catch (e) { onFailure(e); return null; }
  }, [core, onStatus]);
  // A clock-zone choice made in the inspector (이 후보로 미리보기): same handling as a photo edit.
  useEffect(() => {
    const edited = (e: Event) => {
      const result = (e as CustomEvent).detail as EditResult;
      void photoEdit(async () => result);
    };
    window.addEventListener("trailback:edited", edited);
    return () => window.removeEventListener("trailback:edited", edited);
  }, [photoEdit]);
  const setPhotoTime = useCallback((photo: DayPhoto, clock: string) => {
    const zone = day?.timeZoneID ?? trip?.timeZoneID ?? "UTC";
    if (!photo.time) return;
    const [date] = zonedParts(photo.time, zone);
    void photoEdit(() => core.setPhotoTime(photo.photoID, zonedToISO(date, clock, zone), zone, tripID)).then((result) => {
      if (!result?.notice || !trip) return;
      // The photo went to another day: that day is shown with the photo still chosen, as the Mac keeps it in view.
      core.tripMap(tripID).then((whole) => {
        const withDays = withPhotoDays(whole, trip.days);
        setOverview(withDays);
        const number = withDays.features.map((f) => f.properties as { kind?: string; photoID?: string; day?: number })
          .find((p) => p?.kind === "photo" && p.photoID === photo.photoID)?.day;
        const target = trip.days.find((d) => d.number === number);
        if (target && target.id !== dayID) { pendingPhoto.current = photo.photoID; setDayID(target.id); }
      }).catch((e) => onFailure(e));
    });
  }, [core, day, trip, tripID, dayID, photoEdit]);
  // 지도에서 위치 옮기기 (store.beginMapPlacing): the photos being placed on the day map, which shows itself.
  const [placingIDs, setPlacingIDs] = useState<string[] | null>(null);
  const [movedCount, setMovedCount] = useState(0);
  useEffect(() => { setPlacingIDs(null); setMovedCount(0); }, [dayID]);
  const beginPlacing = useCallback((ids: string[]) => {
    setPlacingIDs(ids); setMovedCount(0);
    setMapModeState((m) => (m === "overview" ? "both" : m));
  }, []);
  const placing: Placing | null = placingIDs && core.supports("photo.setPlaces") ? {
    photoIDs: placingIDs, movedCount,
    place: (ids, longitude, latitude) => {
      void photoEdit(() => core.setPhotoPlaces(ids.map((photoID) => ({ photoID, latitude, longitude })), "지도에서 위치 옮기기"))
        .then(() => setMovedCount((n) => n + ids.length));
    },
    restore: (ids) => { void photoEdit(() => core.setPhotoPlaces(ids.map((photoID) => ({ photoID })), "원래 위치로")); },
    done: () => setPlacingIDs(null),
  } : null;
  // A photo dragged onto the day map takes that place; one Ctrl+Z takes it back.
  const dropOnMap = core.supports("photo.setPlaces") ? (ids: string[], longitude: number, latitude: number) => {
    setMoving(null);
    void photoEdit(() => core.setPhotoPlaces(ids.map((photoID) => ({ photoID, latitude, longitude })), "지도에서 위치 옮기기")).then(reloadMaps);
  } : undefined;
  // 여행에서 빼기 and 자동 경로로 되돌리기: photo edits like the rest, taken back with Ctrl+Z.
  const removePhotos = useCallback((list: DayPhoto[]) => {
    if (list.some((p) => p.photoID === selectedPhotoID)) setSelectedPhotoID(null);
    void photoEdit(() => core.removePhotosFromTrip(tripID, list.map((p) => p.photoID)));
  }, [core, tripID, photoEdit, selectedPhotoID, setSelectedPhotoID]);
  const setTray = useCallback((list: DayPhoto[], held: boolean) => {
    void photoEdit(() => core.setTray(tripID, list.map((p) => p.photoID), held));
  }, [core, tripID, photoEdit]);
  const hidePhotos = useCallback((list: DayPhoto[], hidden: boolean) => {
    void photoEdit(() => core.hidePhotos(tripID, list.map((p) => p.photoID), hidden));
  }, [core, tripID, photoEdit]);
  const renameBlock = useCallback((entry: ItineraryEntry, name: string, namerID?: string) => {
    void photoEdit(() => core.renameBlock(namerID ? { tripID, name, namerID } : { tripID, name, photoID: entry.photoIDs[0], start: entry.start }));
  }, [core, tripID, photoEdit]);
  // A job finished without the trip being read again (it failed, or worked quietly): the suggestions and rows are read again.
  // After the others `refresh` does it, once the trip is here: asking at both moments read everything twice.
  useEffect(() => {
    const reread = () => setItineraryRevision((n) => n + 1);
    window.addEventListener("trailback:reread", reread);
    return () => window.removeEventListener("trailback:reread", reread);
  }, []);
  const [otherNames, setOtherNames] = useState<string[]>([]);
  useEffect(() => {
    if (!trip || !secondary || !core.supports("hop.otherNames")) return;
    core.hopOtherNames().then((r) => setOtherNames(r.names)).catch((e) => onFailure(e));
  }, [core, tripID, trip?.days.length, itineraryRevision, secondary]);
  // 이날 기록 옵션: 사진 묶음 처음대로 / 원래대로 복원, each one journal edit with an undo token.
  const dayOptions = trip && dayID && itinerary?.canWrite && core.supports("journal.realign") ? {
    realign: () => { void runEdit((expected) => core.journalRealign({ tripID, day: dayID, expectedRevisionID: expected })); },
    restorePoints: async () => {
      const r = await core.journalRestorePoints(tripID, dayID);
      const label = (p: (typeof r.points)[number]) => p.title ? p.title : p.role === "first" ? `처음 상태 · ${p.timeText}` : p.role === "beforeSession" ? `이번 편집을 시작하기 전 · ${p.timeText}` : `${p.timeText}${p.origin ? ` · ${p.origin}` : ""}`;
      return r.points.map((p) => ({ revisionID: p.revisionID, title: label(p) }));
    },
    restore: (revisionID: string) => { void runEdit((expected) => core.journalRestore({ tripID, day: dayID, revisionID, expectedRevisionID: expected })); },
  } : undefined;
  // 공항·명소 제안 행.
  const [suggestions, setSuggestions] = useState<Suggestion[]>([]);
  useEffect(() => {
    setSuggestions([]);
    if (!trip || !dayID || !secondary || !core.supports("suggestions.list")) return;
    let live = true;
    core.suggestions(tripID, dayID).then((r) => { if (live) setSuggestions(r.suggestions); }).catch((e) => onFailure(e));
    return () => { live = false; };
  }, [core, tripID, dayID, trip?.days.length, itineraryRevision, secondary]);
  const suggestionActions = {
    accept: (x: Suggestion) => { void photoEdit(() => core.acceptSuggestion(tripID, x.id)).then(reloadMaps); },
    dismiss: (x: Suggestion) => { void photoEdit(() => core.dismissSuggestion(tripID, x.id)); },
    acceptAll: () => { void photoEdit(() => core.acceptAllSuggestions(tripID, dayID ?? undefined)).then(reloadMaps); },
  };
  // 사진 없는 장소: added by name and time, renamed, taken away; each an edit with an undo token.
  // 지도에서 보기 from a photo's menu: the map goes to the photo.
  const [focusPhoto, setFocusPhoto] = useState<{ photoID: string; token: number; point?: [number, number] } | null>(null);
  const showPointOnMap = (longitude: number, latitude: number) => setFocusPhoto((f) => ({ photoID: "", token: (f?.token ?? 0) + 1, point: [longitude, latitude] }));
  const showPhotoOnMap = (p: { photoID: string }) => { setSelectedPhotoID(p.photoID); setFocusPhoto((f) => ({ photoID: p.photoID, token: (f?.token ?? 0) + 1 })); };
  // 출발/도착 위치 바꾸기: the end of a move taken to another place, by search or by name.
  const [hopEnd, setHopEnd] = useState<null | { entry: ItineraryEntry; side: "start" | "end"; photoIDs: string[]; name?: string; canRename?: boolean; center?: { latitude: number; longitude: number } }>(null);
  const openHopEnd = (entry: ItineraryEntry, side: "start" | "end", photoIDs: string[], name?: string) => {
    setHopEnd({ entry, side, photoIDs, name });
    if (!core.supports("hop.endTarget")) return;
    void core.hopEndTarget({ tripID, side, rowKey: entry.id, start: entry.start, end: entry.end, ...(side === "start" ? { leaving: photoIDs } : { arriving: photoIDs }), ...(name ? { name } : {}) })
      .then((t) => setHopEnd((h) => (h && h.entry === entry && h.side === side ? { ...h, canRename: t.canRename, center: t.searchLatitude !== undefined && t.searchLongitude !== undefined ? { latitude: t.searchLatitude, longitude: t.searchLongitude } : undefined } : h)))
      .catch(() => {});
  };
  const changeHopEnd = (extra: { place?: { latitude: number; longitude: number; name?: string; kind?: string }; text?: string }) => {
    const h = hopEnd; setHopEnd(null);
    if (!h) return;
    void photoEdit(() => core.hopEndChange({ tripID, side: h.side, rowKey: h.entry.id, start: h.entry.start, end: h.entry.end,
      ...(h.side === "start" ? { leaving: h.photoIDs } : { arriving: h.photoIDs }), ...(h.name ? { name: h.name } : {}), ...extra })).then(reload);
  };
  const [addingStop, setAddingStop] = useState<false | { at?: { latitude: number; longitude: number } }>(false);
  // 지도에서 위치 옮기기 for a place without photos: the next map click is where it goes (Esc leaves).
  const [pickStop, setPickStop] = useState<PlaceStop | null>(null);
  useEffect(() => {
    if (!pickStop) return;
    const key = (e: KeyboardEvent) => { if (e.key === "Escape") setPickStop(null); };
    window.addEventListener("keydown", key);
    return () => window.removeEventListener("keydown", key);
  }, [pickStop]);
  useEffect(() => { setPickStop(null); }, [dayID, tripID]);
  const pickPoint = pickStop ? {
    label: `${pickStop.name} 의 새 위치를 지도에서 누르세요`,
    pick: (longitude: number, latitude: number) => { const st = pickStop; setPickStop(null); void photoEdit(() => core.savePlaceStop({ tripID, id: st.id, latitude, longitude })).then(reloadMaps); },
    cancel: () => setPickStop(null),
  } : null;
  const placeStopActions = {
    rename: (st: PlaceStop, name: string) => { void photoEdit(() => core.savePlaceStop({ tripID, id: st.id, name })); },
    remove: (st: PlaceStop) => { void photoEdit(() => core.removePlaceStop(tripID, st.id)); },
    add: () => setAddingStop({}),
    moveTo: (st: PlaceStop) => { setPickStop(st); setMapModeState((m) => (m === "overview" ? "both" : m)); },
  };
  const addPlaceStop = (place: FoundPlace, clock: string) => {
    setAddingStop(false);
    const date = day?.date;
    if (!date) return;
    // The clock is in the day's zone; the core wants an instant, so ask it through the photos' own offset.
    const sample = photos.find((p) => p.time && p.localTime);
    const offsetMs = sample ? Date.parse(sample.time!) - Date.parse(`${date}T${sample.localTime!.length === 5 ? sample.localTime + ":00" : sample.localTime}Z`) : 0;
    const instant = new Date(Date.parse(`${date}T${clock}:00Z`) + offsetMs).toISOString();
    void photoEdit(() => core.savePlaceStop({ tripID, name: place.title, latitude: place.coordinates[1], longitude: place.coordinates[0], time: instant, timeIsEstimate: false, kind: place.kind }));
  };
  // 임시 보관함: the held photos of every day, read again after each edit.
  const [trayOver, setTrayOver] = useState(false);
  const [tray, setTrayPhotos] = useState<DayPhoto[]>([]);
  useEffect(() => {
    if (!trip || !core.supports("trip.setTray")) return;
    let live = true;
    // The held photos come with trip.open; after an edit the trip is read again for them.
    const fresh = itineraryRevision === 0 ? Promise.resolve({ tray: trip.tray }) : core.currentTrip(tripID);
    fresh.then(async (read) => {
      const ids = new Set(read.tray ?? []);
      if (!ids.size) { if (live) setTrayPhotos([]); return; }
      const lists = await Promise.all(trip.days.filter((d) => d.photoCount > 0).map((d) => core.dayPhotos(tripID, d.id).then((r) => r.photos)));
      if (live) setTrayPhotos(lists.flat().filter((p) => ids.has(p.photoID)));
    }).catch((e) => onFailure(e));
    return () => { live = false; };
  }, [core, tripID, trip?.days.length, itineraryRevision]);
  // 간판 글자로 장소 제안: shown under the day's photos; 쓰기 places them, 지우기 drops the suggestion.
  const [signs, setSigns] = useState<SignSuggestion[]>([]);
  useEffect(() => {
    if (!trip || !secondary || !core.supports("signs.suggestions")) return;
    let live = true;
    core.signSuggestions(tripID).then((r) => { if (live) setSigns(r.suggestions); }).catch((e) => onFailure(e));
    return () => { live = false; };
  }, [core, tripID, trip?.days.length, itineraryRevision, secondary]);
  // 간판 글자 읽기 (ArchiveStore.startBackgroundSignReading): while the app is idle and 사진 장면 읽기 is on, the open trip's photos
  // without a trusted place are read once per opening; the suggestions come back under the photos when the job ends.
  const signsAsked = useRef<string | null>(null);
  useEffect(() => {
    if (!trip || !scenes || !core.supports("signs.read") || signsAsked.current === tripID) return;
    if (!scenes.idleReading || !scenes.sceneReading || scenes.paused || scenes.running) return;
    signsAsked.current = tripID;
    // Its end reads the trip again like any other job's.
    core.readSigns(tripID).catch(() => {});
  }, [core, tripID, trip, scenes]);
  // 랜드마크 방문 질문.
  const [landmarks, setLandmarks] = useState<Map<string, LandmarkVisit>>(new Map());
  useEffect(() => {
    if (!trip || !secondary || !core.supports("landmark.visits")) return;
    let live = true;
    core.landmarkVisits(tripID).then((r) => { if (live) setLandmarks(new Map(r.visits.map((v) => [v.id, v]))); }).catch((e) => onFailure(e));
    return () => { live = false; };
  }, [core, tripID, trip?.days.length, itineraryRevision, secondary]);
  const answerLandmark = useCallback((v: LandmarkVisit, decision: "confirmed" | "rejected" | "chose", key?: string) => {
    void photoEdit(() => core.answerLandmark(tripID, v.id, decision, key));
  }, [core, tripID, photoEdit]);
  // 이날 타지 않은 이동 수단.
  const [dayModes, setDayModes] = useState<Awaited<ReturnType<Core["dayModes"]>> | null>(null);
  useEffect(() => {
    setDayModes(null);
    if (!trip || !dayID || !secondary || !core.supports("day.modes")) return;
    let live = true;
    core.dayModes(tripID, dayID).then((r) => { if (live) setDayModes(r); }).catch((e) => onFailure(e));
    return () => { live = false; };
  }, [core, tripID, dayID, trip?.days.length, itineraryRevision, secondary]);
  const revertHop = useCallback((entry: ItineraryEntry) => {
    const hop = entry.hop;
    if (!hop?.movementID) return;
    void photoEdit(() => core.revertHop({ tripID, movementID: hop.movementID!, requestID: hop.requestID, start: entry.start, end: entry.end }))
      .then(() => core.tripMap(tripID).then((whole) => setOverview(trip ? withPhotoDays(whole, trip.days) : whole)).catch((e) => onFailure(e)));
  }, [core, tripID, photoEdit, trip]);
  // 경로 그리기: opened from a hop's menu on the day map; 저장 is an edit Ctrl+Z takes back.
  const reloadMaps = useCallback(() => {
    setItineraryRevision((n) => n + 1);
    core.tripMap(tripID).then((whole) => setOverview(trip ? withPhotoDays(whole, trip.days) : whole)).catch((e) => onFailure(e));
  }, [core, tripID, trip]);
  const routeSaved = useCallback((result: EditResult) => {
    if (result.status) onStatus(result.status);
    reloadMaps();
    const token = result.undoToken;
    if (token) undoStack.current.push(() => photoEdit(() => core.undoEdit(token)).then(reloadMaps));
  }, [core, onStatus, reloadMaps, photoEdit]);
  const routeDrawing = useRouteDrawing(core, tripID, routeSaved, onStatus);
  useEffect(() => {
    window.dispatchEvent(new CustomEvent("trailback:drawing", { detail: { active: routeDrawing.active } }));
    return () => { window.dispatchEvent(new CustomEvent("trailback:drawing", { detail: { active: false } })); };
  }, [routeDrawing.active]);
  // 일정에서 옮기기: the photos being moved and the gaps they can be let go in (itinerary.gaps); Return or a click lets them go.
  const [moving, setMoving] = useState<{ photoIDs: string[]; gaps: LandingGap[]; active: string | null } | null>(null);
  const beginMove = useCallback(async (photoIDs: string[]) => {
    if (!dayID || !photoIDs.length || !core.supports("itinerary.gaps")) return;
    try {
      const found = await core.itineraryGaps({ tripID, day: dayID, photoIDs });
      if (found.notice) onStatus(found.notice);
      const movable = photoIDs.filter((id) => !found.kept?.includes(id));
      if (!movable.length || !found.gaps.length) {
        // A day with nothing to land beside: the photos go to that day itself (photo.moveToDay).
        if (movable.length && core.supports("photo.moveToDay")) { void photoEdit(() => core.moveToDay(tripID, movable, dayID)).then(reload); return; }
        onStatus("이 사진은 옮길 수 있는 자리가 없습니다"); return;
      }
      setMoving({ photoIDs: movable, gaps: found.gaps, active: null });
    } catch (e) { onFailure(e); }
  }, [core, tripID, dayID, onStatus]);
  const landMoving = useCallback(async (gap: LandingGap) => {
    if (!moving || !dayID) return;
    const ids = moving.photoIDs;
    const done = await photoEdit(() => core.itineraryLand({ tripID, day: dayID, photoIDs: ids, gapID: gap.id }));
    if (done) { setMoving(null); setPicked(new Set()); reload(); }
  }, [moving, dayID, core, tripID, photoEdit, reload]);
  useEffect(() => { setMoving(null); }, [dayID, tripID]);
  // A photo dropped on a day in the navigator: that day opens and the photo starts moving there.
  const pendingMove = useRef<{ day: string; ids: string[] } | null>(null);
  useEffect(() => {
    const p = pendingMove.current;
    if (p && p.day === dayID) { pendingMove.current = null; void beginMove(p.ids); }
  }, [dayID, beginMove]);
  useEffect(() => {
    if (!moving) return;
    const key = (e: KeyboardEvent) => {
      const t = e.target as HTMLElement | null;
      if (t?.closest("input, textarea, [contenteditable=true]")) return;
      if (e.key === "Escape") { e.preventDefault(); setMoving(null); return; }
      const order = moving.gaps.map((g) => g.id);
      if (e.key === "ArrowDown" || e.key === "ArrowUp") {
        e.preventDefault();
        const at = moving.active ? order.indexOf(moving.active) : -1;
        const next = at < 0 ? (e.key === "ArrowDown" ? 0 : order.length - 1) : Math.min(order.length - 1, Math.max(0, at + (e.key === "ArrowDown" ? 1 : -1)));
        setMoving({ ...moving, active: order[next] ?? null });
        document.querySelector(`[data-gap="${CSS.escape(order[next] ?? "")}"]`)?.scrollIntoView({ block: "nearest" });
      }
      if (e.key === "Enter") {
        const gap = moving.gaps.find((g) => g.id === moving.active);
        if (gap) { e.preventDefault(); void landMoving(gap); }
      }
    };
    window.addEventListener("keydown", key, true);
    return () => window.removeEventListener("keydown", key, true);
  }, [moving, landMoving]);
  const drawHop = useCallback(async (entry: ItineraryEntry) => {
    const hop = entry.hop;
    if (!hop) return;
    setPlacingIDs(null);
    const modeOf: Record<string, "Walking" | "Road vehicle" | "Cycling" | "Unknown"> = { walking: "Walking", road: "Road vehicle", cycling: "Cycling" };
    const current = hop.chosen ?? hop.mode;
    const opened = await routeDrawing.start(hop.routeID ? { routeID: hop.routeID } : { movementID: hop.movementID },
      current ? modeOf[current] ?? (["rail", "flight", "ferry"].includes(current) ? "Unknown" : undefined) : undefined);
    if (opened) setMapModeState((m) => (m === "overview" ? "both" : m));
  }, [routeDrawing]);
  const drawGap = useCallback(async (startPhotoID: string, endPhotoID: string) => {
    setPlacingIDs(null);
    const opened = await routeDrawing.start({ startPhotoID, endPhotoID });
    if (opened) setMapModeState((m) => (m === "overview" ? "both" : m));
  }, [routeDrawing]);
  const eraseRoute = useCallback((entry: ItineraryEntry) => {
    const routeID = entry.hop?.routeID;
    if (routeID) void photoEdit(() => core.eraseRoute(routeID)).then(reloadMaps);
  }, [core, photoEdit, reloadMaps]);
  useEffect(() => { routeDrawing.cancel(); }, [dayID]);
  const [timeEditRequest, setTimeEditRequest] = useState<{ photoID: string; token: number; point?: [number, number] } | null>(null);
  useEffect(() => {
    const key = (e: KeyboardEvent) => {
      if (!(e.ctrlKey || e.metaKey) || e.shiftKey || pressedLetter(e) !== "z") return;
      const target = e.target as HTMLElement | null;
      if (target?.closest("input, textarea, [contenteditable=true]")) return;
      // Outside a text field, never let the browser undo an old field edit.
      e.preventDefault();
      const last = undoStack.current.pop();
      if (last) void last();
    };
    window.addEventListener("keydown", key);
    return () => window.removeEventListener("keydown", key);
  }, []);
  useEffect(() => { undoStack.current = undoStackOf(tripID); }, [tripID]);
  const step = useCallback((delta: number) => {
    setPreviewing((current) => {
      if (!current) return current;
      const index = photos.findIndex((p) => p.photoID === current.photoID);
      const next = photos[index + delta] ?? current;
      setSelectedPhotoID(next.photoID);
      return next;
    });
  }, [photos]);
  const closePreview = useCallback(() => setPreviewing(null), []);

  // 여행 > 이전 날 / 다음 날 from the menu bar.
  useEffect(() => {
    const command = (e: Event) => {
      const name = (e as CustomEvent).detail as string;
      if (name.startsWith("map:")) { setMapMode(name.slice(4) as MapMode); return; }
      // 일기 > 일기 쓰기: a memo after the selected photo's group, else at the day's end.
      if (name === "journal:write" && trip && dayID) {
        setDraftNote({ beforePhotoID: rowAfter(itineraryRef.current?.entries ?? [], selectedPhotoID) });
        return;
      }
      // 여행 > 선택한 사진 > 지도에서 위치 옮기기: the selected photo, else every photo of the day.
      if (name === "photo:move" && selectedPhotoID) { void beginMove(actingRef.current); return; }
      if (name === "photo:place") { beginPlacing(selectedPhotoID ? actingRef.current : photos.map((p) => p.photoID)); return; }
      if (name === "photo:remove" && selectedPhotoID) { const list = photos.filter((x) => actingRef.current.includes(x.photoID)); if (list.length) removePhotos(list); return; }
      // 여행 > 선택한 사진 > 시간 바꾸기: the selected photo's time field opens in the itinerary.
      if (name.startsWith("draw:mode:")) { routeDrawing.chooseMode(name.slice(10) as Parameters<typeof routeDrawing.chooseMode>[0]); return; }
      if (name === "hop:draw" && selectedHop) { void drawHop(selectedHop); return; }
      if (name === "hop:revert" && selectedHop) { revertHop(selectedHop); return; }
      if (name.startsWith("hop:mode:") && selectedHop) {
        const raw = name.slice(9);
        void chooseHopMode(selectedHop, raw === "none" ? undefined : raw as HopModeRaw);
        return;
      }
      if (name === "photo:time" && selectedPhotoID) { setTimeEditRequest({ photoID: selectedPhotoID, token: Date.now() }); return; }
      if (!trip || (name !== "previousDay" && name !== "nextDay")) return;
      const index = trip.days.findIndex((d) => d.id === dayID);
      const next = trip.days[index + (name === "nextDay" ? 1 : -1)];
      if (next) setDayID(next.id);
    };
    window.addEventListener("trailback:command", command);
    return () => window.removeEventListener("trailback:command", command);
  }, [trip, dayID, core, tripID, selectedPhotoID, onStatus, photos, beginMove, beginPlacing, removePhotos, selectedHop, drawHop, revertHop, chooseHopMode]);

  // The map's hover preview: the day's photos as day.photos gives them (cached thumbnails and times),
  // read once per day for spots of another day on the whole-trip map.
  const dayPhotoCache = useRef(new Map<string, Promise<DayPhoto[]>>());
  useEffect(() => { dayPhotoCache.current.clear(); }, [itineraryRevision]);
  // Each photo's day as the maps place it, for spots that span days.
  const photoDayNumber = useCallback((photoID: string) => {
    for (const f of [...(overview?.features ?? []), ...(map?.features ?? [])]) {
      const p = f.properties as { kind?: string; photoID?: string; day?: number };
      if (p?.kind === "photo" && p.photoID === photoID && typeof p.day === "number") return p.day;
    }
    return undefined;
  }, [overview, map]);
  const previewPhotos = useCallback(async (group: PhotoGroup): Promise<PreviewPhoto[]> => {
    const known = new Map(photos.map((p) => [p.photoID, p]));
    const missing = group.photoIDs.filter((id) => !known.has(id));
    if (missing.length > 0 && trip) {
      const numbers = new Set(missing.map((id) => photoDayNumber(id) ?? group.day));
      const days = trip.days.filter((d) => numbers.has(d.number));
      for (const d of days.length > 0 ? days : trip.days) {
        let call = dayPhotoCache.current.get(d.id);
        if (!call) { call = core.dayPhotos(tripID, d.id).then((r) => r.photos); dayPhotoCache.current.set(d.id, call); }
        for (const p of await call.catch(() => [] as DayPhoto[])) known.set(p.photoID, p);
      }
    }
    return group.photoIDs.map((id) => ({ photoID: id, thumbPath: known.get(id)?.thumbPath, localTime: known.get(id)?.localTime }));
  }, [core, trip, tripID, photos, photoDayNumber]);
  // A double click on a map photo: its day in the itinerary, the photo shown large.
  const pendingOpen = useRef<string | null>(null);
  const openFromMap = useCallback((photoID: string, dayNumber?: number) => {
    const here = photos.find((p) => p.photoID === photoID);
    if (here) { setSelectedPhotoID(photoID); setPreviewing(here); return; }
    const number = photoDayNumber(photoID) ?? dayNumber;
    const target = trip?.days.find((d) => d.number === number);
    if (target && target.id !== dayID) { pendingPhoto.current = photoID; pendingOpen.current = photoID; setDayID(target.id); }
  }, [photos, trip, dayID, setSelectedPhotoID, photoDayNumber]);
  useEffect(() => {
    const id = pendingOpen.current;
    const photo = id ? photos.find((p) => p.photoID === id) : undefined;
    if (photo) { pendingOpen.current = null; setPreviewing(photo); }
  }, [photos]);
  // 연결한 장소·랜드마크: map.places for each map, each visit's day and its "11월 2일 08:31–09:30" line added here.
  const placesRead = useCallback(async (day?: string, includedNumbers?: number[] | null): Promise<PlacePin[]> => {
    if (!trip) return [];
    const included = includedNumbers ? trip.days.filter((d) => includedNumbers.includes(d.number)).map((d) => d.id) : undefined;
    const { pins, marks = [] } = await core.mapPlaces({ tripID, ...(day ? { day } : {}), ...(included ? { includedDays: included } : {}) });
    // 공항 정류장: an airport pin with the flights that left from or reached it.
    const airports: PlacePin[] = core.supports("air.stops")
      ? await core.airStops(tripID, day).then((r) => r.stops.map((a) => ({
          title: a.iata ? `${a.name} (${a.iata})` : a.name, coordinates: [a.longitude, a.latitude] as [number, number], photoCount: 0,
          visits: a.visits.map((v) => ({ id: v.legID, title: `${v.departing ? "출발" : "도착"} · ${v.from} → ${v.to}`, basis: v.conflicting ? "기록이 서로 맞지 않습니다" : `근거 ${v.observationCount}건`, photoIDs: [], start: v.time, end: v.time })),
        }))).catch((e) => { onFailure(e); return []; })
      : [];
    const marked: PlacePin[] = marks.map((m) => ({ title: m.title, coordinates: m.coordinates, photoCount: 0,
      visits: [{ id: m.id, title: m.id.startsWith("landmark:") ? "확인한 명소" : "직접 넣은 장소", photoIDs: [], start: m.time, end: m.time }] }));
    return [...pins, ...marked, ...airports].map((pin) => ({ ...pin, visits: pin.visits.map((v) => {
      const at = Date.parse(v.start);
      const d = trip.days.find((x) => Date.parse(x.start) <= at && at < Date.parse(x.end));
      const zone = d?.timeZoneID ?? trip.timeZoneID;
      const date = new Date(at).toLocaleDateString(locale, { timeZone: zone, month: "long", day: "numeric" });
      const clock = (iso: string) => new Date(iso).toLocaleTimeString("en-GB", { timeZone: zone, hour: "2-digit", minute: "2-digit", hour12: false });
      const span = clock(v.start) === clock(v.end) ? clock(v.start) : `${clock(v.start)}–${clock(v.end)}`;
      return { ...v, day: d?.number, dateLine: `${date} ${span}` };
    }) }));
  }, [core, trip, tripID]);
  // The same answer asked twice within a moment (the map redraws when its lines or photos arrive, and each redraw asked again: 240 KB
  // and 0.5 s of the core's time each) is read once.
  const placesRecent = useRef(new Map<string, { at: number; pins: Promise<PlacePin[]> }>());
  const placesFor = useCallback((day?: string, includedNumbers?: number[] | null): Promise<PlacePin[]> => {
    const key = `${tripID}|${day ?? ""}|${(includedNumbers ?? []).join(",")}|${itineraryRevision}`;
    const found = placesRecent.current.get(key);
    if (found && Date.now() - found.at < 4000) return found.pins;
    const pins = placesRead(day, includedNumbers);
    placesRecent.current.set(key, { at: Date.now(), pins });
    pins.catch(() => placesRecent.current.delete(key));
    return pins;
  }, [tripID, itineraryRevision, placesRead]);
  const dayPlaces = useMemo(() => (core.supports("map.places") && settled && dayID ? () => placesFor(dayID) : undefined), [placesFor, dayID, settled]);
  const overviewPlaces = useMemo(() => (core.supports("map.places") && settled ? () => placesFor(undefined, includedDays) : undefined), [placesFor, includedDays, settled]);

  // 사진 묶음 (the photo options' 묶음 items, 일기 > 선택한 사진에서 새 묶음 시작): each edit saves at once and
  // goes on the Ctrl+Z stack; 묶음 합치기 may ask, under the block, where the photos coming in should stand.
  const runEdit = useCallback(async (call: (expected?: string) => Promise<JournalChange>) => {
    const change = await journalCall(call);
    if (!change) return;
    reload();
    const token = change.undoToken;
    if (change.followUps?.length) setFollowUps((f) => [...f, ...change.followUps!.map((q) => ({ ...q, undoToken: token }))]);
    if (token) undoStack.current.push(() => {
      // Taking the edit back withdraws its questions too.
      setFollowUps((f) => f.filter((q) => q.undoToken !== token));
      return photoEdit(() => core.undoEdit(token)).then(reload);
    });
  }, [core, journalCall, reload, photoEdit]);
  // 한 곳으로 모으기 / 나눠 보기 / 앱 판단으로 되돌리기 on the map's expansion capsule: one undo step, the map groups read again.
  const setBundle = useMemo(() => (core.supports("map.setBundleShape") && dayID ? (bundleID: string, choice: "gather" | "spread" | "app") => {
    void runEdit((expected) => core.setBundleShape({ tripID, day: dayID, bundleID, choice, expectedRevisionID: expected })).then(reloadMaps);
  } : undefined), [core, tripID, dayID, runEdit, reloadMaps]);
  const answerFollowUp = useCallback(async (followUp: FollowUp, accept: boolean) => {
    setFollowUps((f) => f.filter((q) => q.id !== followUp.id));
    try {
      const result = await core.answerFollowUp(followUp.id, accept);
      setItineraryRevision((n) => n + 1);
      reloadMaps();
      const token = result.undoToken;
      if (token) undoStack.current.push(() => photoEdit(() => core.undoEdit(token)).then(reloadMaps));
    } catch (e) { onFailure(e); }
  }, [core, onStatus, photoEdit, reloadMaps]);
  // 새 묶음: which photos make the new block, from the anchor to the other end, asked before anything is made.
  const [newRun, setNewRun] = useState<{ anchor: string; end: string; refusal?: string } | null>(null);
  useEffect(() => { setNewRun(null); }, [dayID]);
  const runOrder = useMemo(() => photos.map((p) => p.photoID), [photos]);
  const runRange = useMemo(() => {
    if (!newRun) return null;
    const a = runOrder.indexOf(newRun.anchor), b = runOrder.indexOf(newRun.end);
    if (a < 0 || b < 0) return null;
    return runOrder.slice(Math.min(a, b), Math.max(a, b) + 1);
  }, [newRun?.anchor, newRun?.end, runOrder]);
  useEffect(() => {
    if (newRun && !runOrder.includes(newRun.anchor)) setNewRun(null);
  }, [runOrder]);
  useEffect(() => {
    if (!runRange || !dayID || runRange.length === 0) return;
    let live = true;
    core.runRefusal({ tripID, day: dayID, firstPhotoID: runRange[0], lastPhotoID: runRange.at(-1)! })
      .then((r) => { if (live) setNewRun((n) => (n ? { ...n, refusal: r.refusal } : n)); }).catch((e) => onFailure(e));
    return () => { live = false; };
  }, [runRange?.[0], runRange?.at(-1), dayID]);
  const makeNewRun = useCallback(() => {
    if (!newRun || newRun.refusal || !runRange?.length || !dayID) return;
    const first = runRange[0], last = runRange.at(-1)!;
    setNewRun(null);
    void runEdit((expected) => core.makeRun({ tripID, day: dayID, firstPhotoID: first, lastPhotoID: last, expectedRevisionID: expected }));
  }, [newRun, runRange, dayID, core, tripID, runEdit]);
  useEffect(() => {
    if (!newRun) return;
    const key = (e: KeyboardEvent) => {
      if (e.ctrlKey || e.metaKey || e.altKey) return;
      if ((e.target as HTMLElement | null)?.closest("input, textarea, select, [contenteditable=true]")) return;
      if (e.key === "Escape") { setNewRun(null); e.preventDefault(); e.stopPropagation(); }
      else if (e.key === "Enter") { makeNewRun(); e.preventDefault(); e.stopPropagation(); }
      else if (e.key === "ArrowUp" || e.key === "ArrowDown") {
        const at = runOrder.indexOf(newRun.end);
        const next = runOrder[Math.min(runOrder.length - 1, Math.max(0, at + (e.key === "ArrowUp" ? -1 : 1)))];
        if (next) setNewRun({ ...newRun, end: next });
        e.preventDefault(); e.stopPropagation();
      }
    };
    window.addEventListener("keydown", key, true);
    return () => window.removeEventListener("keydown", key, true);
  }, [newRun, runOrder, makeNewRun]);
  const runOptions = useCallback(async (photo: DayPhoto): Promise<RunOption[]> => {
    if (!dayID || !core.supports("journal.runOptions") || !itinerary?.canWrite) return [];
    try { return (await core.runOptions({ tripID, day: dayID, photoID: photo.photoID })).items; } catch { return []; }
  }, [core, tripID, dayID, itinerary?.canWrite]);
  const chooseRunOption = useCallback((option: RunOption) => {
    if (!dayID) return;
    if (option.action === "newRun" && option.firstPhotoID) {
      setNewRun({ anchor: option.firstPhotoID, end: option.lastPhotoID ?? option.firstPhotoID });
    } else if (option.action === "mergeRun" && option.photoID) {
      const photoID = option.photoID;
      void runEdit((expected) => core.mergeRun({ tripID, day: dayID, photoID, expectedRevisionID: expected }));
    } else if (option.action === "setCover" && option.cellID && option.photoID) {
      const { cellID, photoID } = option as { cellID: string; photoID: string };
      void runEdit((expected) => core.setRunCover({ tripID, day: dayID, cellID, photoID, expectedRevisionID: expected }));
    } else if (option.action === "unmakeRun" && option.cellID) {
      const cellID = option.cellID;
      void runEdit((expected) => core.unmakeRun({ tripID, day: dayID, cellID, expectedRevisionID: expected }));
    }
  }, [core, tripID, dayID, runEdit]);
  // A photo chosen in the itinerary; with Shift while 새 묶음 asks, the range now ends there.
  // Ctrl-click picks a photo to move with others, Shift-click picks the range from the last pick (ItineraryState.togglePick / pickRange).
  const [picked, setPicked] = useState<Set<string>>(new Set());
  const pickAnchor = useRef<string | null>(null);
  {
    const inDay = new Set(photos.map((p) => p.photoID));
    actingRef.current = !selectedPhotoID ? [] : !newRun && picked.has(selectedPhotoID) ? photos.filter((p) => picked.has(p.photoID) && inDay.has(p.photoID)).map((p) => p.photoID) : [selectedPhotoID];
  }
  const actingCount = actingRef.current.length;
  useEffect(() => { countListener.current?.(actingCount); }, [actingCount]);
  useEffect(() => () => countListener.current?.(0), []);
  useEffect(() => { setPicked(new Set()); pickAnchor.current = null; }, [dayID, tripID]);
  // What the edit moved, took out or held is no longer picked.
  useEffect(() => { setPicked((s) => (s.size && runOrder.some((id) => s.has(id)) ? new Set([...s].filter((id) => runOrder.includes(id) && !tray.some((p) => p.photoID === id))) : s.size ? new Set() : s)); }, [runOrder, tray]);
  const selectInItinerary = useCallback((id: string, extend?: boolean, toggle?: boolean) => {
    if (extend && newRun && runOrder.includes(id)) { setNewRun({ ...newRun, end: id }); return; }
    if (!newRun && toggle) {
      setPicked((s) => { const n = new Set(s); if (!n.delete(id)) n.add(id); return n; });
      pickAnchor.current = id;
    } else if (!newRun && extend) {
      const a = pickAnchor.current ? runOrder.indexOf(pickAnchor.current) : -1, b = runOrder.indexOf(id);
      setPicked((s) => { const n = new Set(s); if (a < 0 || b < 0) n.add(id); else runOrder.slice(Math.min(a, b), Math.max(a, b) + 1).forEach((x) => n.add(x)); return n; });
      pickAnchor.current = a < 0 ? id : pickAnchor.current;
    }
    setSelectedPhotoID(id);
  }, [newRun, runOrder, setSelectedPhotoID]);
  // 일기 > 선택한 사진에서 새 묶음 시작 (Ctrl+Alt+G): the selected photo's newRun item.
  useEffect(() => {
    const command = (e: Event) => {
      if ((e as CustomEvent).detail !== "journal:newRun" || !selectedPhotoID) return;
      const photo = photos.find((p) => p.photoID === selectedPhotoID);
      if (!photo) return;
      void runOptions(photo).then((items) => { const item = items.find((i) => i.action === "newRun"); if (item) chooseRunOption(item); })
    };
    window.addEventListener("trailback:command", command);
    return () => window.removeEventListener("trailback:command", command);
  }, [selectedPhotoID, photos, runOptions, chooseRunOption]);

  // The toolbar never wraps: what does not fit goes behind », rightmost first, as the Mac's toolbar does.
  const bar = useRef<HTMLElement>(null);
  useLayoutEffect(() => {
    const el = bar.current;
    if (!el) return;
    let busy = false;
    const fit = () => {
      if (busy) return;
      busy = true;
      const items = [...el.querySelectorAll<HTMLElement>("[data-ov]")];
      const more = el.querySelector<HTMLElement>(".toolbar-more");
      items.forEach((i) => { i.hidden = false; });
      if (more) more.hidden = true;
      let n = 0;
      while (el.scrollWidth > el.clientWidth + 1 && n < items.length) {
        if (more) more.hidden = false;
        items[items.length - 1 - n].hidden = true;
        n++;
      }
      // Hiding changes the attributes only, so this does not call itself again.
      busy = false;
    };
    fit();
    const resize = new ResizeObserver(fit);
    resize.observe(el);
    const mutate = new MutationObserver(fit);
    mutate.observe(el, { childList: true, subtree: true, characterData: true });
    return () => { resize.disconnect(); mutate.disconnect(); };
  });
  if (opening.state === "failed") {
    return (
      <div className="unavailable">
        <h2>여행을 열지 못했습니다</h2>
        <p className="supporting">{opening.reason}</p>
        <button onClick={() => setAttempt((n) => n + 1)}>다시 열기</button>
      </div>
    );
  }
  if (!trip) return <div className="unavailable"><div className="spinner" aria-hidden="true" /><p>여행을 여는 중…</p></div>;

  const canGroup = core.supports("map.photoGroups");
  const searchPlaces = core.supports("places.search")
    ? (text: string, viewport: { latitude: number; longitude: number; latitudeSpan: number; longitudeSpan: number }) => core.searchPlaces({ text, tripID, viewport })
    : undefined;
  // 이 근처 사진 보기: the first of them is chosen, on its own day.
  const showNearby = (ids: string[]) => {
    const first = ids[0];
    if (!first) return;
    const time = (overview?.features ?? []).map((f) => f.properties as { kind?: string; photoID?: string; day?: number })
      .find((p) => p?.kind === "photo" && p.photoID === first)?.day;
    const target = trip?.days.find((d) => d.number === time);
    if (target && target.id !== dayID) { pendingPhoto.current = first; setDayID(target.id); }
    else setSelectedPhotoID(first);
  };
  const overviewMap = !settled ? <MapToCome /> : (
    <MapView collection={gathered} days={trip.days} severalDaysColor={trip.severalDaysColor} day={day}
      bounds={includedDays ? boundsOf(gathered) : union(boundsOf(overview), trip.bounds)} dark={dark} selectedPhotoID={selectedPhotoID} focusPhoto={focusPhoto} onSelectPhoto={setSelectedPhotoID}
      onSelectDay={selectDayNumber} onRevealLine={revealLine} overview
      label={mapMode === "both" ? (includedDays ? `여행 지도 · 선택 ${includedDays.length}일` : "전체 지도") : undefined}
      searchPlaces={searchPlaces} onShowPhotos={showNearby} takesFind={mapMode === "overview"} spanFocus={spanFocus}
      includedDays={includedDays} onIncludedDays={setIncludedDays} previewPhotos={previewPhotos} onOpenPhoto={openFromMap} loadPlaces={overviewPlaces}
      loadGroups={canGroup ? async (viewport) => {
        const groups = await core.photoGroups({ tripID, viewport });
        return includedDays ? groups.filter((g) => g.day === undefined || includedDays.includes(g.day)) : groups;
      } : undefined} />
  );
  const dayMap = !settled || !map ? <MapToCome /> : (
    <MapView onAddPlaceAt={core.supports("placeStop.save") && day ? (at) => setAddingStop({ at }) : undefined} collection={map} days={trip.days} severalDaysColor={trip.severalDaysColor} day={day}
      bounds={boundsOf(map) ?? trip.bounds} dark={dark} selectedPhotoID={selectedPhotoID} focusPhoto={focusPhoto} pickPoint={pickPoint} onDropPhotos={dropOnMap} onSetBundle={setBundle} onSelectPhoto={setSelectedPhotoID}
      onRevealLine={revealLine} label={mapMode === "both" && day ? `${day.number}일차` : undefined} previewPhotos={previewPhotos} onOpenPhoto={openFromMap} loadPlaces={dayPlaces}
      searchPlaces={searchPlaces} onShowPhotos={showNearby} takesFind={mapMode !== "overview"} spanFocus={spanFocus}
      groupsRevision={itineraryRevision} loadGroups={canGroup && dayID ? (viewport) => core.photoGroups({ tripID, day: dayID, viewport }) : undefined}  placing={routeDrawing.active ? null : placing} drawing={routeDrawing.drawing} editPanel={routeDrawing.active ? <RouteDrawingPanel state={routeDrawing} /> : <><RoadCandidatesBar state={road} /><NotebookGroupChips groups={notebookGroups} onOpen={setOpenGroup} /></>} roadLegs={road.lines} roadFit={road.fit} />
  );
  return (
    <div className="trip">
      <header className="toolbar" ref={bar}>
        <div className="toolbar-titles">
          <h2 className="toolbar-title">{trip.title}</h2>
          <div className="toolbar-subtitle" title={subtitle(trip, summary)}>{subtitle(trip, summary)}</div>
        </div>
        {toolbar?.canAnalyze && (toolbar.analyzing
          ? <button type="button" data-ov="" title="경로 찾기를 멈춥니다 · 이미 찾은 경로는 남습니다 (Ctrl+.)" onClick={() => sendCommand("stopAnalyze")}>멈추기</button>
          : <button type="button" data-ov="" className={toolbar.needsAnalysis ? "prominent" : ""} disabled={toolbar.busy}
              title={toolbar.busy ? "다른 작업이 끝나면 누를 수 있습니다 · 상태 줄에서 멈출 수 있습니다"
                : toolbar.needsAnalysis ? "사진과 위치 기록으로 도로를 따라 경로를 다시 그립니다 (Ctrl+Shift+R)"
                : "남은 이동만 이어서 찾습니다 · 이미 찾은 경로와 저장한 지도는 그대로 씁니다 (Ctrl+Shift+R)"}
              onClick={() => sendCommand("analyze")}><svg className="btn-icon" width="14" height="14" viewBox="0 0 24 24" fill="none" stroke="currentColor" strokeWidth="2" strokeLinecap="round" strokeLinejoin="round" aria-hidden="true"><circle cx="6" cy="18" r="2"/><circle cx="18" cy="6" r="2"/><path d="M8 18h6a4 4 0 0 0 0-8h-4a4 4 0 0 1 0-8"/></svg>경로 다시 찾기</button>)}
        {scenes && (
          <div className="idle-reading" data-ov="">
            <button type="button" className={`idle-switch ${scenes.idleReading && scenes.sceneReading ? "on" : ""}`} aria-pressed={scenes.idleReading && scenes.sceneReading} onClick={toggleIdle}
              title={scenes.idleReading && scenes.sceneReading ? "앱이 쉬는 동안 이 PC의 로컬 모델이 사진을 읽고 있습니다 · 누르면 멈춥니다" : "누르면 앱이 쉬는 동안 이 PC의 로컬 모델이 남은 사진을 읽습니다 · 사진은 이 PC를 떠나지 않습니다"}>쉴 때 사진 읽기</button>
            
          </div>
        )}
        <div className="segmented" role="radiogroup" aria-label="지도" title="전체 지도, 하루 지도 또는 둘을 함께 봅니다">
          {MAP_MODES.map((m) => (
            <button key={m.tag} role="radio" aria-checked={mapMode === m.tag} className={mapMode === m.tag ? "on" : ""}
              onClick={() => setMapMode(m.tag)}>{m.title}</button>
          ))}
        </div>
        {toolbar?.canBook && <button type="button" data-ov="" title="책 만들기 (Ctrl+Shift+E)" onClick={() => sendCommand("book")}><svg className="btn-icon" width="14" height="14" viewBox="0 0 24 24" fill="none" stroke="currentColor" strokeWidth="2" strokeLinecap="round" strokeLinejoin="round" aria-hidden="true"><path d="M4 4h12a3 3 0 0 1 3 3v13H7a3 3 0 0 1-3-3z"/><path d="M4 17a3 3 0 0 1 3-3h12"/></svg>책 만들기</button>}
        {toolbar?.canEdit && (
          <span className="split-button" data-ov="" title="이름·기간과 사진을 고칩니다 · 화살표: 지도에서 사진 위치 옮기기">
            <button type="button" onClick={() => sendCommand("editTrip")}><svg className="btn-icon" width="14" height="14" viewBox="0 0 24 24" fill="none" stroke="currentColor" strokeWidth="2" strokeLinecap="round" strokeLinejoin="round" aria-hidden="true"><path d="M4 20l1-4L16 5l3 3L8 19z"/></svg>여행 편집</button>
            <button type="button" className="chevron" aria-label="여행 편집 메뉴" aria-haspopup="menu"
              onClick={(e) => { const r = e.currentTarget.getBoundingClientRect(); showMenu(r.left, r.bottom + 4, [
                { title: "여행 정보…", run: () => sendCommand("editTrip") },
                { title: "사진 위치 옮기기", run: () => sendCommand("photo:place") },
              ]); }}>▾</button>
          </span>
        )}
        <button type="button" className="toolbar-more" hidden aria-haspopup="menu" aria-label="더 보기" title="창이 좁아 가려진 동작"
          onClick={(e) => {
            const r = e.currentTarget.getBoundingClientRect();
            const hidden = [...(bar.current?.querySelectorAll<HTMLElement>("[data-ov][hidden]") ?? [])];
            showMenu(r.left, r.bottom + 4, hidden.map((el) => {
              const main = (el.matches("button") ? el : el.querySelector("button")) as HTMLButtonElement | null;
              return { title: (main?.textContent?.trim() || main?.getAttribute("aria-label") || ""), disabled: !main || main.disabled, run: () => main?.click() };
            }));
          }}>»</button>
        {toolbar?.canInspect && <button type="button" className={toolbar.inspectorShown ? "on" : ""} aria-pressed={toolbar.inspectorShown}
          title={toolbar.inspectorShown ? "사진 정보 닫기 · 오른쪽 패널을 닫습니다" : "사진 정보 보기 · 고른 사진의 정보를 오른쪽 패널에 엽니다"}
          aria-label="사진 정보" onClick={() => sendCommand("toggleInspector")}><svg className="btn-icon" width="14" height="14" viewBox="0 0 24 24" fill="none" stroke="currentColor" strokeWidth="2" strokeLinecap="round" strokeLinejoin="round" aria-hidden="true"><circle cx="12" cy="12" r="9"/><path d="M12 11v6M12 7.5v.5"/></svg></button>}
      </header>
      {moving && (
        <div className="moving-bar" role="status">
          <span>사진 {moving.photoIDs.length}장을 옮기는 중 · 놓을 자리를 누르거나 ↑↓ 로 고르고 Return</span>
          <span className="spacer" />
          <button type="button" onClick={() => setMoving(null)}>완료 (Esc)</button>
        </div>
      )}
      {openGroup && <Suspense fallback={null}><NotebookGroupSheet core={core} tripID={tripID} group={openGroup} dark={dark} onClose={() => setOpenGroup(null)}
        onReveal={(g, id) => { const target = trip.days.find((d) => d.id === g.day); if (target && target.id !== dayID) { if (id) pendingPhoto.current = id; setDayID(target.id); } else if (id) setSelectedPhotoID(id); }} /></Suspense>}
      {road.detail && <RoadEvidenceSheet leg={road.detail} source={road.result?.source ?? ""} photos={photos} onClose={() => road.setDetail(null)} onOpenPhoto={(p) => { road.setDetail(null); setPreviewing(p); }} />}
      <Split storageKey="recall.workspace.vertical.fraction" minFirst={220} minSecond={260} label="지도와 일정 너비"
        first={
          mapMode === "overview" ? overviewMap : mapMode === "day" ? dayMap : (
            <div className="maps-both">
              <Split axis="vertical" storageKey="recall.workspace.maps.fraction" minFirst={130} minSecond={130} label="전체 지도와 하루 지도 높이"
                first={<div className="maps-pane">{overviewMap}</div>} second={<div className="maps-pane">{dayMap}</div>} />
            </div>
          )
        }
        second={
          <div className="story-pane">
            {day && <DayNavigator days={trip.days} selected={day} onSelect={selectDay}
              onDropPhotos={core.supports("itinerary.gaps") ? (d, ids) => { setMoving(null); if (d.id === dayID) void beginMove(ids); else { pendingMove.current = { day: d.id, ids }; setDayID(d.id); } } : undefined} dark={dark}
              writing={trip.writableDays !== undefined ? { written: trip.writtenDays ?? 0, of: trip.writableDays } : undefined} />}
            <div className={stale ? "story kept" : "story"} ref={storyRefCallback}>
            {trip.days.map((d, at) => (
              <DayBlock key={d.id} day={d} active={d.id === dayID} near={Math.abs(at - trip.days.findIndex((x) => x.id === dayID)) <= 1} read={readDay} dark={dark} heights={heights}
                onActivate={activate} onOpen={setPreviewing} onResize={keepPlace}
                slots={d.id === dayID ? [
                  (tray.length > 0 || (moving && core.supports("trip.setTray"))) && (
              <div className={`tray${trayOver ? " drop-over" : ""}`} role="group" aria-label={`임시 보관 사진 ${tray.length}장`}
                // While photos are being moved, a drop here holds them out of the route (HoldingTraySection).
                onDragOver={moving ? (e) => { e.preventDefault(); setTrayOver(true); } : undefined} onDragLeave={() => setTrayOver(false)}
                onDrop={moving ? (e) => { e.preventDefault(); setTrayOver(false); const ids = moving.photoIDs; setMoving(null); setTray(photos.filter((p) => ids.includes(p.photoID)), true); } : undefined}
                title={moving ? "옮기는 사진을 끌어 놓거나 누르면 임시 보관함에 넣습니다 · 경로에서 잠시 빠집니다" : undefined}>
                <div className="tray-head caption"><strong>임시 보관함</strong><span className="supporting"> · {tray.length > 0 ? `사진 ${tray.length}장 · ` : ""}지도와 경로에서 빠집니다</span></div>
                <div className="tray-photos">
                  {tray.map((p) => (
                    <button key={p.photoID} className="tray-photo" draggable={core.supports("itinerary.land")}
                      onDragStart={(e) => { e.dataTransfer.setData("text/plain", p.photoID); e.dataTransfer.setData("application/x-trailback-photo", p.photoID); e.dataTransfer.effectAllowed = "move"; setTimeout(() => void beginMove([p.photoID]), 0); }}
                      onDragEnd={(e) => { if (e.dataTransfer.dropEffect === "none") setMoving(null); }} title={`${p.filename ?? ""} · 우클릭: 그대로 되돌리기`}
                      onClick={() => setPreviewing(p)}
                      onContextMenu={(e) => { e.preventDefault(); showMenu(e.clientX, e.clientY, [
                        { title: "그대로 되돌리기", run: () => setTray([p], false) },
                        ...(core.supports("itinerary.land") ? [{ title: "일정에서 옮기기", run: () => { setSelectedPhotoID(p.photoID); void beginMove([p.photoID]); } }] : []),
                        ...(core.supports("photo.setPlaces") ? [{ title: "지도에서 위치 옮기기", run: () => { setSelectedPhotoID(p.photoID); beginPlacing([p.photoID]); } }] : []),
                      ]); }}>
                      {p.thumbPath ? <img src={platform.fileUrl(p.thumbPath)} alt="" draggable={false} /> : <span className="photo-missing" />}
                    </button>
                  ))}
                </div>
              </div>
            ),
                  doubts.filter((d) => d.dayID === dayID).map((d) => (
              <div key={d.camera} className="sign-suggestion caption" role="group" aria-label="카메라 시계 확인">
                <div><strong>카메라 시계를 확인할까요?</strong><span className="supporting"> · {d.words}</span></div>
                <div className="sign-actions">
                  <button title="이 카메라 사진의 시간을 직접 바꿉니다 · 앱은 시계를 옮기지 않습니다"
                    onClick={() => { setSelectedPhotoID(d.photoID); setTimeEditRequest({ photoID: d.photoID, token: Date.now() }); }}>시간 고치기</button>
                  <button aria-label="시계는 맞아요" title="시계는 맞아요" onClick={() => void core.answerClockDoubt(tripID, d.camera, true).then(setDoubts).catch((e) => onFailure(e))}>×</button>
                </div>
              </div>
            )),
                  dayModes && dayModes.choices.length > 0 && dayID && (
              <div className="day-modes caption" role="group" aria-label="이날 타지 않은 이동 수단">
                <span className="supporting">이날 타지 않은 이동 수단</span>
                {dayModes.choices.map((c) => (
                  <label key={c.mode} title={c.help}>
                    <input type="checkbox" checked={c.unused || c.wholeTrip} disabled={!dayModes.editable || c.wholeTrip}
                      onChange={(e) => void photoEdit(() => core.setUnusedMode(tripID, dayID, c.mode, e.target.checked))} />
                    {c.title}
                  </label>
                ))}
              </div>
            ),
                  newRun && runRange && (
                // ItineraryNewRunBar: how many, the keys, and 만들기 / 취소; a range the day would refuse says why.
                <div className="new-run-bar" role="group" aria-label={`새 묶음 · 사진 ${runRange.length}장`}>
                  <span aria-hidden="true">▣</span>
                  {newRun.refusal
                    ? <span className="supporting new-run-text" title={newRun.refusal}>{newRun.refusal}</span>
                    : <span className="tabular new-run-text" title="↑↓ 또는 Shift-클릭으로 묶을 사진 범위 바꾸기">사진 {runRange.length}장으로 새 묶음 · Return 만들기 · Esc 취소</span>}
                  <span className="spacer" />
                  <button type="button" onClick={() => setNewRun(null)}>취소</button>
                  <button type="button" className="prominent" disabled={!!newRun.refusal} onClick={makeNewRun}>만들기</button>
                </div>
              ),
                  itinerary && day
                ? <Itinerary signs={signs} onSign={{ accept: (photoID, whole) => void photoEdit(() => core.acceptSign(tripID, photoID, whole)), dismiss: (photoID) => void photoEdit(() => core.dismissSign(tripID, photoID)) }} day={day} entries={entries} photos={photos} warning={itinerary.warning} dark={dark}
                    selectedPhotoID={selectedPhotoID} picked={picked} onSelect={selectInItinerary} onOpen={setPreviewing}
                    runOptions={core.supports("journal.runOptions") ? runOptions : undefined} onRunOption={chooseRunOption}
                    runRange={runRange ? new Set(runRange) : null} followUps={followUps} onAnswer={(q, accept) => void answerFollowUp(q, accept)}
                    journal={itinerary.journal} invitation={itinerary.invitation} newNoteID={draftNote ? DRAFT_NOTE : null} notes={notes} gapPhotos={core.supports("gap.photos") && core.supports("trip.addPhotos") && dayID ? { load: (b, a) => core.gapPhotos({ tripID, day: dayID, beforePhotoID: b, afterPhotoID: a }).then((r) => r.photos), add: async (ids) => { await photoEdit(() => core.addPhotosToTrip(tripID, ids)); reload(); } } : undefined} onGapRoute={core.supports("route.draft") ? (a, b) => void drawGap(a, b) : undefined} moving={moving ? { gaps: moving.gaps, active: moving.active, hover: (id) => setMoving((m) => (m ? { ...m, active: id ?? (m.active && m.gaps.some((g) => g.id === m.active) ? m.active : null) } : m)), land: (g) => void landMoving(g), cancel: () => setMoving(null) } : undefined} onMove={core.supports("itinerary.land") ? (ps) => void beginMove(ps.map((p) => p.photoID)) : undefined} onGapNote={notes ? (before) => setDraftNote({ beforePhotoID: before }) : undefined} onShowHop={showHop} litRow={litRow}
                    onHopMode={core.supports("hop.setMode") ? chooseHopMode : undefined}
                    onSetTime={core.supports("photo.setTime") ? setPhotoTime : undefined} timeEditRequest={timeEditRequest}
                    onPlace={core.supports("photo.setPlaces") ? (p, acting) => { setSelectedPhotoID(p.photoID); beginPlacing([p.photoID, ...(acting ?? []).map((x) => x.photoID).filter((x) => x !== p.photoID)]); } : undefined}
                    landmarks={landmarks} onLandmark={core.supports("landmark.answer") ? answerLandmark : undefined}
                    onHide={core.supports("photo.hide") ? hidePhotos : undefined}
                    dayOptions={dayOptions} suggestions={suggestions} onSuggestion={core.supports("suggestion.accept") ? suggestionActions : undefined}
                    onSplitMoves={core.supports("move.join") ? (start, end, apart, takesPhotos) => void photoEdit(() => core.joinMoves({ tripID, start, end, apart, ...(takesPhotos ? { takesPhotos } : {}) })) : undefined}
                    onNotFlight={core.supports("day.setUnusedMode") && dayID ? () => void photoEdit(() => core.setUnusedMode(tripID, dayID, "Flight", true)) : undefined}
                    onRenameBlock={core.supports("block.rename") ? renameBlock : undefined} otherNames={otherNames} placeStops={itinerary.places} onPlaceStop={core.supports("placeStop.save") ? placeStopActions : undefined}
                    onTray={core.supports("trip.setTray") ? setTray : undefined}
                    onRemovePhotos={core.supports("trip.removePhotos") ? removePhotos : undefined}
                    onRevertHop={core.supports("hop.revert") ? revertHop : undefined}
                    onDrawHop={core.supports("route.draft") ? (e) => void drawHop(e) : undefined}
                    onEraseRoute={core.supports("route.erase") ? eraseRoute : undefined}
                    onShowOnMap={showPhotoOnMap} onShowPoint={showPointOnMap}
                    onShiftGroup={core.supports("photo.shiftTimes") ? (ps, seconds) => void photoEdit(() => core.shiftPhotoTimes(ps.map((p) => p.photoID), seconds, tripID)).then(reload) : undefined}
                    onHopEnd={core.supports("hop.endChange") ? openHopEnd : undefined}
                    onReturnDay={core.supports("photo.returnToCaptureDay") ? (ps) => void photoEdit(() => core.returnToCaptureDay(tripID, ps.map((p) => p.photoID))).then(reload) : undefined}
                    onShowInfo={(p) => { setSelectedPhotoID(p.photoID); sendCommand("showInspector"); }} />
                : core.supports("day.itinerary") && !(day && itineraryFailed === day.id)
                  // The Mac always shows the day's itinerary; the photo gallery stands in only for a core that cannot make one.
                  ? <div className="story-empty supporting" role="status"><div className="spinner" aria-hidden="true" /> 일정을 불러오는 중…</div>
                  : core.supports("day.itinerary")
                    ? <div className="story-empty supporting" role="alert">이 날의 일정을 읽지 못했습니다. 다른 날을 눌렀다가 돌아오세요.</div>
                    : <DayPhotos photos={photos} selectedPhotoID={selectedPhotoID} onSelect={setSelectedPhotoID} onOpen={setPreviewing} />,
                  <UnplacedPhotos rough={photos.filter((p) => p.roughPosition)} away={photos.filter((p) => p.placement === "unreachable" && !p.hidden)} hidden={photos.filter((p) => p.hidden)} onPlaceAt={core.supports("photo.setPlaces") ? (p, la, lo) => { setSelectedPhotoID(p.photoID); void photoEdit(() => core.setPhotoPlaces([{ photoID: p.photoID, latitude: la, longitude: lo }], "그 자리에서 옮기기")).then(() => beginPlacing([p.photoID])); } : undefined} onSetTimeAt={core.supports("photo.setTime") ? (p, time, zone) => { setSelectedPhotoID(p.photoID); void photoEdit(() => core.setPhotoTime(p.photoID, time, zone, tripID, { estimated: true })); } : undefined} onHide={core.supports("photo.hide") ? hidePhotos : undefined} onRemove={core.supports("trip.removePhotos") ? removePhotos : undefined} untimed={untimed} selectedPhotoID={selectedPhotoID} onSelect={setSelectedPhotoID} onOpen={setPreviewing}
                onUseRecorded={core.supports("photo.choosePlacement") ? (p) => void photoEdit(() => core.choosePlacement(tripID, p.photoID, "recorded")).then(reloadMaps) : undefined}
                onPlace={core.supports("photo.setPlaces") ? (p) => { setSelectedPhotoID(p.photoID); beginPlacing([p.photoID]); } : undefined} />,
                ] : undefined} />
            ))}
            </div>
          </div>
        } />
      {hopEnd && <HopEndDialog core={core} tripID={tripID} side={hopEnd.side} name={hopEnd.name} canRename={hopEnd.canRename !== false} center={hopEnd.center} onCancel={() => setHopEnd(null)} onType={(text) => changeHopEnd({ text })}
        onChoose={(p) => changeHopEnd({ place: { latitude: p.coordinates[1], longitude: p.coordinates[0], name: p.title, kind: p.kind === "airportTerminal" || p.kind === "landmark" ? p.kind : "place" } })} />}
      {addingStop && day && <PlaceStopDialog core={core} tripID={tripID} at={addingStop.at} defaultTime={photos.find((p) => p.localTime)?.localTime?.slice(0, 5) ?? "12:00"} onAdd={addPlaceStop} onCancel={() => setAddingStop(false)} />}
      {attachmentView && <PhotoPreview core={core} photo={{ photoID: "attachment", filename: attachmentView.label, localTime: "", locationBasis: "", placement: "" } as DayPhoto} filePath={attachmentView.path} onClose={() => setAttachmentView(null)} onStep={() => {}} />}
      {previewing && <PhotoPreview core={core} photo={previewing} onClose={closePreview} onStep={step} />}
    </div>
  );
}

/** "2025년 11월 2일 ~ 11월 6일 · 5일 · 사진 31장" (TripWorkspaceView.subtitle), until the core writes it. */
function subtitle(trip: TripResult & { subtitle?: string }, summary?: TripSummary) {
  if (trip.subtitle) return trip.subtitle;
  if (!summary) return "";
  return [period(summary.start, summary.end, summary.timeZoneID), daysWord(trip.days.length), `사진 ${grouped(summary.photoCount)}장`].join(" · ");
}

/**
 * Gives each photo the number of the day it was taken on, when the core has not: the day whose span
 * holds its time, as the Mac's `days.first { $0.contains(time) }`.
 */
function withPhotoDays(collection: MapCollection, days: DaySummary[]): MapCollection {
  const spans = days.map((d) => ({ n: d.number, a: Date.parse(d.start), b: Date.parse(d.end) }));
  return {
    ...collection,
    features: collection.features.map((f) => {
      const p = f.properties as any;
      if (p?.kind !== "photo" || p.day !== undefined || !p.time) return f;
      const t = Date.parse(p.time);
      const day = spans.find((s) => t >= s.a && t < s.b)?.n;
      return day === undefined ? f : { ...f, properties: { ...p, day } };
    }),
  };
}

/** [west, south, east, north] of everything on a day's map, or null when it is empty. */
function readDays(raw: string | null): number[] | null {
  try { const days = raw ? JSON.parse(raw) : null; return Array.isArray(days) && days.length ? days.filter((d) => typeof d === "number") : null; }
  catch { return null; }
}

function boundsOf(collection: MapCollection | null): [number, number, number, number] | null {
  if (!collection) return null;
  // The core's own frame when it gives one (the Mac's day map fit).
  if (collection.bbox?.length === 4) return collection.bbox as [number, number, number, number];
  let w = Infinity, s = Infinity, e = -Infinity, n = -Infinity;
  const visit = (c: any) => {
    if (typeof c[0] === "number") { w = Math.min(w, c[0]); e = Math.max(e, c[0]); s = Math.min(s, c[1]); n = Math.max(n, c[1]); }
    else c.forEach(visit);
  };
  for (const f of collection.features) if (f.geometry && "coordinates" in f.geometry) visit(f.geometry.coordinates);
  return w === Infinity ? null : [w, s, e, n];
}

/** The box holding both: a line's arc (a flight) can bulge past the trip's photo bounds. */
function union(a: [number, number, number, number] | null, b: [number, number, number, number] | null | undefined) {
  if (!a) return b ?? null;
  if (!b) return a;
  return [Math.min(a[0], b[0]), Math.min(a[1], b[1]), Math.max(a[2], b[2]), Math.max(a[3], b[3])] as [number, number, number, number];
}

/** A memo being written that the core does not hold yet: where it will stand, and its cell once saved. */
interface DraftNote { beforePhotoID?: string; cellID?: string }
const DRAFT_NOTE = "draft-note";

/** 일기 쓰기 puts the memo after the selected photo's row: before the next row, else at the day's end. */
/** The hop row a clicked line stands for: its move, else the hop whose times hold the line's middle or
 * overlap it most, else the photo row it overlaps. */
function revealedRow(entries: ItineraryEntry[], line: { start: number; end: number; movementID?: string }): string | undefined {
  const overlap = (e: ItineraryEntry) => Math.min(Date.parse(e.end), line.end + 1000) - Math.max(Date.parse(e.start), line.start - 1000);
  const hops = entries.filter((e) => e.kind === "hop" && e.start && e.end);
  const own = line.movementID ? hops.find((e) => e.hop?.movementID === line.movementID) : undefined;
  if (own) return own.id;
  const best = (list: ItineraryEntry[]) => list.map((e) => [e, overlap(e)] as const).filter(([, o]) => o >= 0).sort((a, b) => b[1] - a[1])[0]?.[0];
  return best(hops)?.id ?? best(entries.filter((e) => e.kind === "photos" && e.start && e.end))?.id;
}

function rowAfter(entries: ItineraryEntry[], photoID: string | null): string | undefined {
  if (!photoID) return undefined;
  const rows = entries.filter((e) => e.kind === "photos");
  const index = rows.findIndex((e) => e.photoIDs.includes(photoID));
  return index >= 0 ? rows[index + 1]?.photoIDs[0] : undefined;
}

/** The day's entries with the memo being written where the core will put it: just before its row, else at the end. */
function withDraftNote(entries: ItineraryEntry[], draft: DraftNote | null): ItineraryEntry[] {
  if (!draft) return entries;
  const note: ItineraryEntry = { id: DRAFT_NOTE, kind: "note", cellKind: "note", text: "", start: "", end: "", localStart: "", localEnd: "",
    symbol: "", photoIDs: [], index: 0, count: 1 };
  const at = draft.beforePhotoID ? entries.findIndex((e) => e.kind === "photos" && e.photoIDs[0] === draft.beforePhotoID) : -1;
  const list = at >= 0 ? [...entries.slice(0, at), note, ...entries.slice(at)] : [...entries, note];
  // Its place among the memos standing with it, for 위로/아래로 이동.
  const i = list.indexOf(note);
  let first = i; while (first > 0 && list[first - 1].kind === "note") first--;
  let last = i; while (last + 1 < list.length && list[last + 1].kind === "note") last++;
  note.index = i - first; note.count = last - first + 1;
  return list;
}
