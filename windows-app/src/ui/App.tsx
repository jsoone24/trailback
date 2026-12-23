import { markJobs } from "./timings";
import { bindThumbs } from "./Thumb";
import { CoreError } from "../core/rpc";
import { failureWord } from "../core/failureWords";
import { isEnglish } from "../i18n/index";
import { useCallback, useEffect, useMemo, useRef, useState } from "react";
import { Core, type ImportReport as Report, type JobDone, type JobProgress, type MapQuestion, type LibraryResult, type LibrarySummary, type PhotoSource, type TripSummary, type TripResult, type WatchStatus, type ScenesStatus } from "../core/api";
import { platform } from "../platform";
import { useDark } from "./useDark";
import { sendCommand } from "./commands";
import { ContextMenuHost } from "./ContextMenu";
import { NetworkImportSheet } from "./NetworkImportSheet";
import { Confirm, Dialog } from "./Dialog";
import { grouped } from "./format";
import { ImportReport, importSummary } from "./ImportReport";
import { StatusBar } from "./StatusBar";
import { MenuBar, type Menu } from "./MenuBar";
import { PhotoInspector } from "./PhotoInspector";
import { Settings } from "./Settings";
import { BookExport, sheetJobs } from "./BookExport";
import { PhotoBrowser } from "./PhotoBrowser";
import { Sidebar, samePlace, type Place } from "./Sidebar";
import { TripEditor } from "./TripEditor";
import { TripView } from "./TripView";
import { forgetFirstScreen, keepFirstScreen, readFirstScreen, type FirstScreen } from "./firstScreenCache";
import { Welcome } from "./Welcome";

type CoreState = { state: "starting" } | { state: "ready" } | { state: "failed"; reason: string };
const LAST_LIBRARY = "library.last";
const RECENT_LIBRARIES = "library.recent";
/** The libraries opened lately, newest first (最近 열어 본 보관함). */
function recentLibraries(): string[] {
  try { const list = JSON.parse(localStorage.getItem(RECENT_LIBRARIES) ?? "[]"); return Array.isArray(list) ? list.filter((p) => typeof p === "string").slice(0, 8) : []; } catch { return []; }
}
function rememberLibrary(path: string) {
  localStorage.setItem(RECENT_LIBRARIES, JSON.stringify([path, ...recentLibraries().filter((p) => p !== path)].slice(0, 8)));
}
const placeKey = (libraryID: string) => `library.place.${libraryID}`;
const libraryName = (path: string) => path.split(/[\\/]/).filter(Boolean).pop()?.replace(/\.(trailback|journeylibrary)$/, "") ?? path;


/** Where to land in a library just opened: the place shown last time, else the newest trip, else 모든 사진. */
function restoredPlace(result: LibraryResult): Place {
  try {
    const saved = JSON.parse(localStorage.getItem(placeKey(result.libraryID)) ?? "null") as Place | null;
    if (saved?.kind === "all" || saved?.kind === "source") return saved;
    if (saved?.kind === "trip" && result.trips.some((t) => t.id === saved.id)) return saved;
  } catch { /* an older value */ }
  const newest = [...result.trips].sort((a, b) => b.start.localeCompare(a.start))[0];
  return newest ? { kind: "trip", id: newest.id } : { kind: "all" };
}

/** A failed call as the status line's failure: the core's words, what to try, and the system's own text for 기술 정보 보기. */
export function failureOf(e: unknown): { message: string; suggestion?: string; technical?: string; recovery?: string } {
  const detail = e instanceof CoreError ? e.detail : {};
  const what = e instanceof CoreError ? failureWord(e.method, e.params) : undefined;
  return { message: what ? `${what} · ${(e as Error).message}` : (e as Error).message, suggestion: detail.suggestion, technical: detail.technical, recovery: detail.recovery };
}

/** The core's technical text and recovery action behind a failed call (OwnerErrorText), for the alert. */
const detailOf = (e: unknown) => failureOf(e);

export function App() {
  const core = useMemo(() => { const c = new Core(platform.core); bindThumbs(c); return c; }, []);
  // The book's map pictures are drawn here when the core asks (map.snapshot).
  useEffect(() => core.handle("map.snapshot", async (params) => (await import("../map/snapshot")).mapSnapshot(params)), [core]);
  const dark = useDark();
  const [coreState, setCoreState] = useState<CoreState>({ state: "starting" });
  const [library, setLibrary] = useState<LibraryResult | null>(null);
  const [trips, setTrips] = useState<TripSummary[]>([]);
  const [summary, setSummary] = useState<LibrarySummary | null>(null);
  const [opening, setOpening] = useState<string | null>(null);
  // The first screen kept from the last run: drawn at once, before the core is ready, while the library's files are as they
  // were when it was kept. The core's own answers replace it (and nothing on it can be used until they do).
  const [ghost, setGhost] = useState<FirstScreen | null>(null);
  const [place, setPlaceState] = useState<Place>({ kind: "all" });
  const [status, setStatus] = useState("");
  // What holds for the open trip (its first warning), shown when nothing else is (tripStandingNotice).
  const [tripNotice, setTripNotice] = useState("");
  const [openLine, setOpenLine] = useState<{ id: string; line: string } | null>(null);
  const [error, setErrorState] = useState<string | null>(null);
  /** The error's own detail, behind the alert's 기술 정보 복사 (the Mac's errorTechnical). */
  const [errorTechnical, setErrorTechnical] = useState("");
  const [showsTechnical, setShowsTechnical] = useState(false);
  /** The one action the alert offers besides closing it (OwnerErrorText.recovery): "openAnotherLibrary", "refreshFolders" or "none". */
  const reportFailure = useCallback((e: unknown) => { if (e instanceof CoreError && e.kind === "cancelled") return; /* a trip already left */ setStatus(""); setFailure(failureOf(e)); }, []);
  const [errorRecovery, setErrorRecovery] = useState("openAnotherLibrary");
  const setError = useCallback((text: string | null, technical = "", recovery = "openAnotherLibrary") => { setErrorState(text); setErrorTechnical(text ? technical : ""); setErrorRecovery(recovery); setShowsTechnical(false); }, []);
  const [editing, setEditing] = useState<{ tripID?: string; aroundPhotoID?: string } | null>(null);
  // The removal asked about: the trip or folder, and the core's question for it.
  const [removing, setRemoving] = useState<{ kind: "trip" | "folder"; id: string; title: string; message: string; action: string } | null>(null);
  const [refresh, setRefresh] = useState(0);
  // The trip 여행으로 이동 returns to (the Mac's selectedTripID, kept while 모든 사진 is shown).
  const [lastTripID, setLastTripID] = useState<string | null>(null);
  // The running job (사진 가져오기) and what the last one left.
  const [job, setJob] = useState<JobProgress | null>(null);
  // A short job can end before the call that started it returns: its end must not be undone by that return.
  const endedJobs = useRef(new Set<string>());
  const [failure, setFailure] = useState<{ message: string; suggestion?: string; technical?: string; recovery?: string } | null>(null);
  const [report, setReport] = useState<Report | null>(null);
  const [showsReport, setShowsReport] = useState(false);
  // A different library starts without the last library's 가져오기 결과.
  useEffect(() => { setReport(null); setShowsReport(false); }, [library?.path]);
  const [importSelection, setImportSelection] = useState<string[] | null>(null);
  const [revealPhotoID, setRevealPhotoID] = useState<string | null>(null);
  const [selectedPhotoID, setSelectedPhotoID] = useState<string | null>(null);
  /** How many photos 선택한 사진 acts on (the selected one and those picked with it): the menu says 사진 N장 when several. */
  const [menuPhotoCount, setMenuPhotoCount] = useState(0);
  const [showsSettings, setShowsSettings] = useState(false);
  // The photo panel's width: 260 to 360, 290 at first, kept (the Mac's inspectorColumnWidth).
  const [inspectorWidth, setInspectorWidthState] = useState(() => Math.min(360, Math.max(260, Number(localStorage.getItem("inspector.width")) || 290)));
  const setInspectorWidth = (w: number) => { const v = Math.round(Math.min(360, Math.max(260, w))); localStorage.setItem("inspector.width", String(v)); setInspectorWidthState(v); };
  const dragInspector = (e: React.PointerEvent<HTMLDivElement>) => {
    e.preventDefault();
    const startX = e.clientX, start = inspectorWidth;
    const move = (m: PointerEvent) => setInspectorWidth(start + (startX - m.clientX));
    const up = () => { window.removeEventListener("pointermove", move); window.removeEventListener("pointerup", up); };
    window.addEventListener("pointermove", move); window.addEventListener("pointerup", up);
  };
  // 설정 is a window of its own where the shell can make one (the Mac's Settings scene), a sheet otherwise.
  const openSettings = () => {
    if (!platform.openSettingsWindow) { setShowsSettings(true); return; }
    platform.openSettingsWindow().catch(() => setShowsSettings(true));
  };
  const [book, setBook] = useState<{ tripID: string; title: string; day?: string } | null>(null);
  const [showsInspector, setShowsInspectorState] = useState(() => localStorage.getItem("inspector.shown") === "true");
  const [groupsRAW, setGroupsRAWState] = useState(() => localStorage.getItem("photos.groupsRAWCompanions") !== "false");
  const setGroupsRAW = (on: boolean) => { localStorage.setItem("photos.groupsRAWCompanions", String(on)); setGroupsRAWState(on); };
  const setShowsInspector = (on: boolean) => { localStorage.setItem("inspector.shown", String(on)); setShowsInspectorState(on); };

  // 새 사진 자동 추가: each folder's state, and what arrives.
  const [sceneStatus, setSceneStatus] = useState<ScenesStatus | null>(null);
  useEffect(() => {
    const on = (e: Event) => setSceneStatus((e as CustomEvent).detail ?? null);
    window.addEventListener("trailback:scenes", on);
    return () => window.removeEventListener("trailback:scenes", on);
  }, []);
  const [watch, setWatch] = useState<Record<string, WatchStatus>>({});
  // The core answers one call after the other: what the first screen does not need (the counts of 모든 사진, the folders'
  // watch state) is asked after the trip on show is open, so it never stands in front of that trip.open.
  const [afterFirstScreen, setAfterFirstScreen] = useState(false);
  const firstScreenTimer = useRef(0);
  const firstScreenDone = useCallback(() => {
    window.clearTimeout(firstScreenTimer.current); firstScreenTimer.current = 0;
    setAfterFirstScreen((was) => (was ? was : true));
  }, []);
  useEffect(() => {
    if (!library || !afterFirstScreen || !core.supports("sources.watchStatus")) return;
    core.watchStatus().then((r) => setWatch(Object.fromEntries(r.statuses.map((x) => [x.sourceID, x])))).catch((e) => setStatus((e as Error).message));
    return core.onWatchChanged((x) => setWatch((w) => ({ ...w, [x.sourceID]: x })));
  }, [core, library]);
  const loadSummary = useCallback(async (refresh = false) => {
    if (!core.supports("library.summary")) return;
    try { setSummary(await core.librarySummary(refresh)); } catch { setSummary(null); }
  }, [core]);

  const openedRef = useRef(false);
  useEffect(() => {
    void (async () => {
      // The library this start is going to open (the one named on the command line, else the last used): a kept screen of
      // another library is never drawn in front of it.
      const named = await platform.startupLibrary().catch(() => null);
      const path = named ?? localStorage.getItem(LAST_LIBRARY);
      if (!path) return;
      const kept = readFirstScreen(path);
      if (!kept) return;
      const now = await platform.libraryStamp(path).catch(() => null);
      if (openedRef.current) return;
      if (!now || now !== kept.stamp) { forgetFirstScreen(path); return; }
      await platform.allowDirectory(path).catch(() => undefined);
      if (openedRef.current) return;
      localStorage.setItem(`trip.day.${kept.tripID}`, kept.dayID);
      setTrips(kept.trips);
      setPlaceState({ kind: "trip", id: kept.tripID });
      setGhost(kept);
    })();
  }, []);
  // The day on show as last read, kept for the next start 6 s after it (the stamp is taken then, after the first seconds'
  // background writes) and again when the app quits. An edit that is not read again yet leaves nothing to keep.
  const snapshotTimer = useRef(0);
  const snapshot = useRef<{ lib: LibraryResult; trips: TripSummary[]; trip: TripResult; dayID: string; read: FirstScreen["read"] } | null>(null);
  const keepNow = useCallback(async () => {
    const snap = snapshot.current;
    if (!snap) return;
    // A core that keeps the content mark makes it first, so the shell's stamp is the mark, not the files' times.
    if (core.supports("library.contentToken")) await core.contentToken().catch(() => undefined);
    const stamp = await platform.libraryStamp(snap.lib.path).catch(() => null);
    if (stamp && snapshot.current === snap) keepFirstScreen(snap.lib.path, { version: 1, stamp, library: snap.lib, trips: snap.trips, tripID: snap.trip.tripID, trip: snap.trip, dayID: snap.dayID, read: snap.read });
  }, [core]);
  const keepSnapshot = useCallback((lib: LibraryResult, tripList: TripSummary[], snap: { trip: TripResult; dayID: string; read: FirstScreen["read"] } | null) => {
    window.clearTimeout(snapshotTimer.current);
    snapshot.current = snap ? { lib, trips: tripList, ...snap } : null;
    if (snap) snapshotTimer.current = window.setTimeout(() => void keepNow(), 6000);
  }, [keepNow]);
  const keepNowRef = useRef(keepNow); keepNowRef.current = keepNow;
  const opened = useCallback(async (result: LibraryResult) => {
    openedRef.current = true;
    await platform.allowDirectory(result.path);
    // In one step with the library below: with the kept screen gone before the library is here (or while `opening` still
    // stands), the start screen's spinner was drawn for a moment, the trip's view was thrown away with its itinerary and
    // photos, and everything on show was loaded again.
    setGhost(null); setOpening(null);
    localStorage.setItem(LAST_LIBRARY, result.path);
    rememberLibrary(result.path);
    setLibrary(result);
    setTrips(result.trips);
    const first = restoredPlace(result);
    setPlaceState(first);
    setLastTripID(first.kind === "trip" ? first.id : null);
    setSummary(null);
    // The counts of 모든 사진 are read after the first screen is up (on a big library the summary takes seconds), as the
    // Mac draws its window first and fills the counts in as they arrive. When a trip is on show, after its trip.open
    // (or after a minute, should that not come: on a slow drive the trip alone can take 20 s, and the counts read the same drive).
    setAfterFirstScreen(false);
    window.clearTimeout(firstScreenTimer.current);
    if (first.kind === "trip") firstScreenTimer.current = window.setTimeout(() => setAfterFirstScreen(true), 60000);
    else setAfterFirstScreen(true);
  }, []);
  useEffect(() => { if (library && afterFirstScreen) void loadSummary(); }, [library, afterFirstScreen, loadSummary]);

  const open = useCallback(async (path: string, restoring = false) => {
    setOpening(path); setError(null);
    try {
      await opened(await core.openLibrary(path));
    } catch (e) {
      const kind = (e as { kind?: string }).kind;
      // The core's own words for a folder that is not there are English; the Mac's are these.
      const message = kind === "notFound" ? "파일이나 폴더를 찾을 수 없습니다. 드라이브가 연결되어 있는지, 파일을 옮기거나 지우지 않았는지 확인한 뒤 다시 시도하세요." : (e as Error).message;
      if (restoring) {
        // The library opened last (ArchiveStore.restoreLastLibrary): no alert, the start screen says why. One that is
        // gone is forgotten; one that cannot be read now is kept for a later start.
        if (kind === "notFound") { localStorage.removeItem(LAST_LIBRARY); setStatus("지난번에 연 보관함을 찾지 못해 시작 화면을 엽니다"); }
        else setStatus("지난번에 연 보관함을 지금은 읽을 수 없어 시작 화면을 엽니다");
      } else setError(`보관함을 열지 못했습니다\n${message}`, detailOf(e).technical ?? "", detailOf(e).recovery ?? "openAnotherLibrary");
    } finally {
      setOpening(null); setGhost(null);
    }
  }, [core, opened]);
  const openRef = useRef(open); openRef.current = open;

  const coreStops = useRef<number[]>([]);
  const restarted = useRef(false);
  const quittingRef = useRef(false);
  const connect = useCallback(() => {
    setCoreState({ state: "starting" });
    core.connect().then(async () => {
      setCoreState({ state: "ready" });
      // A library named on the command line, else the one used last time, as the Mac app does (restoreLastLibrary).
      const named = restarted.current ? null : await platform.startupLibrary().catch(() => null);
      const last = named ?? localStorage.getItem(LAST_LIBRARY);
      if (last) void open(last, !named);
    }).catch((e) => setCoreState({ state: "failed", reason: (e as Error).message }));
  }, [core, open]);

  useEffect(() => {
    connect();
    return core.client.onExit((detail) => {
      setLibrary(null);
      // The core stopped by itself (a crash, a kill): it is started again once or twice and the last library
      // reopened, with a line saying so; a core that keeps stopping shows its reason instead.
      const now = Date.now();
      coreStops.current = coreStops.current.filter((t) => now - t < 120_000);
      coreStops.current.push(now);
      if (!quittingRef.current && coreStops.current.length <= 2) {
        restarted.current = true;
        setCoreState({ state: "starting" });
        const doing = core.client.unanswered.join(", ");
        // A note, not a state: it goes away by itself once the core is back (a later job's own words replace it).
        const note = "핵심 프로그램이 멈춰 다시 시작합니다 · 하던 작업은 마치지 못했을 수 있습니다" + (doing ? ` · ${doing}` : "");
        setStatus(note);
        setTimeout(() => setStatus((current) => (current === note ? "" : current)), 12_000);
        setTimeout(connect, 600);
      } else setCoreState({ state: "failed", reason: detail });
    });
  }, [core, connect]);

  const chooseLibrary = useCallback(async () => {
    const path = await platform.pickLibrary();
    if (path) await open(path);
  }, [open]);

  const createLibrary = useCallback(async () => {
    const path = await platform.pickNewLibrary();
    if (!path) return;
    setOpening(path); setError(null);
    try {
      await opened(await core.createLibrary(path, libraryName(path)));
    } catch (e) {
      const d = (e as { detail?: { suggestion?: string; technical?: string } }).detail ?? {};
      const kind = (e as { kind?: string }).kind;
      // The core's own words first; then what a person can do about the usual causes of a library that cannot be written.
      setError([
        "보관함을 만들지 못했습니다",
        (e as Error).message,
        d.suggestion ?? (kind === "alreadyExists" ? "같은 이름의 파일이나 폴더가 이미 있습니다. 다른 이름을 쓰세요." : "이 위치에 쓸 수 없는지 확인하세요. 드라이브에 빈 공간이 있는지, 읽기 전용이 아닌지 확인하고, 안 되면 다른 드라이브나 폴더에 만들어 보세요."),
        `만들려던 위치: ${path}`,
      ].filter(Boolean).join("\n"), d.technical ?? "", (d as { recovery?: string }).recovery ?? "openAnotherLibrary");
    } finally {
      setOpening(null);
    }
  }, [core, opened]);

  const closeLibrary = useCallback(async () => {
    await core.closeLibrary().catch(() => undefined);
    localStorage.removeItem(LAST_LIBRARY);
    setLibrary(null); setTrips([]); setSummary(null); setStatus("");
  }, [core]);

  const setPlace = useCallback((next: Place) => {
    setPlaceState(next);
    setSelectedPhotoID(null);
    if (next.kind !== "all") { setImportSelection(null); setRevealPhotoID(null); }
    if (next.kind === "trip") setLastTripID(next.id);
    if (library) localStorage.setItem(placeKey(library.libraryID), JSON.stringify(next));
  }, [library]);

  // `refresh`: the library is read again from disk, as the Mac does after an import, a drive change or 폴더 상태 새로고침
  // (reloadSnapshot); after any other edit the core answers from what the change left.
  const reloadTrips = useCallback(async (refresh = false) => {
    const list = await core.listTrips(refresh);
    setTrips(list);
    setRefresh((n) => n + 1);
    void loadSummary(refresh);
    return list;
  }, [core, loadSummary]);

  // What was just done leaves the status line after a few seconds (ArchiveStatusView).
  const showDone = useCallback((text: string) => {
    setStatus(text);
    setTimeout(() => setStatus((current) => (current === text ? "" : current)), 6000);
  }, []);
  useEffect(() => {
    const on = (e: Event) => { const t = (e as CustomEvent<string>).detail; if (typeof t === "string" && t) showDone(t); };
    window.addEventListener("trailback:status", on);
    return () => window.removeEventListener("trailback:status", on);
  }, [showDone]);

  useEffect(() => core.onPhotosArrived((a) => {
    void reloadTrips(true);
    showDone(a.status ?? a.summary ?? `새 사진 ${a.added}장을 추가했습니다`);
  }), [core, reloadTrips, showDone]);

  // 파일 > 폴더 상태 새로고침 (ArchiveStore.refresh): the library read again, with its folders' state.
  const refreshFolders = useCallback(async () => {
    setStatus("폴더 연결 상태 확인 중…");
    try {
      await reloadTrips(true);
      showDone("폴더 연결 상태를 새로고침했습니다");
    } catch (error) {
      setStatus("");
      setError(`폴더 상태를 새로고침하지 못했습니다\n${String((error as Error)?.message ?? error)}`, detailOf(error).technical ?? "", detailOf(error).recovery ?? "none");
    }
  }, [reloadTrips, loadSummary, showDone]);

  useEffect(() => markJobs(core), [core]);
  // A job's progress and end come as notifications; its end reloads what it changed.
  useEffect(() => {
    // A sheet's own jobs (책 만들기) show in the sheet, not on the status line.
    const offProgress = core.onJobProgress((p) => { if (!sheetJobs.has(p.jobID) && !endedJobs.current.has(p.jobID)) setJob(p); });
    const offDone = core.onJobDone((d: JobDone) => {
      endedJobs.current.add(d.jobID);
      // A sheet's job may have shown on the status line before the sheet claimed it: its end clears that too.
      setJob((current) => (current?.jobID === d.jobID ? null : current));
      if (sheetJobs.has(d.jobID) || d.book) return;
      setJob(null);
      if (d.outcome === "failed" && d.failure) {
        setFailure(d.failure);
        // The Mac shows these as an alert with its own title (백업하지 못했습니다).
        if (d.failure.title) setError([d.failure.title, d.failure.message, d.failure.suggestion].filter(Boolean).join("\n"), d.failure.technical ?? "", d.failure.recovery ?? "none");
        window.dispatchEvent(new CustomEvent("trailback:reread"));
        return;
      }
      setFailure(null);
      if (d.report) {
        setReport(d.report);
        showDone(d.status ?? importSummary(d.report));
        if (d.report.issues.length > 0) setShowsReport(true);
        // A library's first photos go straight to a new trip over their period (finishImport).
        else if (d.report.opensNewTrip && d.report.unassignedPhotoID) setEditing({ aroundPhotoID: d.report.unassignedPhotoID });
      } else if (d.status) showDone(d.status);
      if (core.quietJobs.delete(d.jobID)) { window.dispatchEvent(new CustomEvent("trailback:lines")); window.dispatchEvent(new CustomEvent("trailback:reread")); return; }
      // The open trip follows (`refresh`): it is read once, and its days, map and questions after it.
      void reloadTrips(!!d.report).catch((e) => setStatus((e as Error).message));
    });
    return () => { offProgress(); offDone(); };
  }, [core, reloadTrips, showDone]);

  // 사진 정보 asked from a photo's options.
  useEffect(() => {
    const command = (e: Event) => {
      const name = (e as CustomEvent).detail;
      if (name === "showInspector") setShowsInspector(true);
      else if (name === "toggleInspector") setShowsInspector(!showsInspector);
      else if (name === "analyze") { if (currentTrip) analyze(currentTrip.id); }
      else if (name === "stopAnalyze") { if (analyzing) void core.cancelJob(analyzing).catch((err) => setStatus((err as Error).message)); }
      else if (name === "book") { if (currentTrip) setBook({ tripID: currentTrip.id, title: currentTrip.title, day: localStorage.getItem(`trip.day.${currentTrip.id}`) ?? undefined }); }
      else if (name === "editTrip") { if (currentTrip && canEdit) setEditing({ tripID: currentTrip.id }); }
    };
    window.addEventListener("trailback:command", command);
    return () => window.removeEventListener("trailback:command", command);
  });

  // 경로 다시 찾기: the job now finding the open trip's route, which the menu can stop.
  const [analyzing, setAnalyzing] = useState<string | null>(null);
  const [analyzingTrip, setAnalyzingTrip] = useState<string | null>(null);
  useEffect(() => { if (!analyzing) setAnalyzingTrip(null); }, [analyzing]);
  // A route pass the core started on its own after an edit only reports progress ("<trip> · 경로 찾는 중…"): the spinner
  // follows that line too (the Mac shows 경로 찾는 중 for any refining), and goes when no such line comes for a while.
  const [refiningTrip, setRefiningTrip] = useState<string | null>(null);
  const tripsRef = useRef<TripSummary[]>([]); tripsRef.current = trips;
  useEffect(() => {
    let timer: ReturnType<typeof setTimeout> | undefined;
    const off = core.onJobProgress((p) => {
      if (!p.activity.includes("경로 찾는 중")) return;
      const trip = tripsRef.current.find((t) => p.activity.startsWith(`${t.title} ·`));
      if (!trip) return;
      setRefiningTrip(trip.id);
      clearTimeout(timer);
      timer = setTimeout(() => setRefiningTrip(null), 4000);
    });
    return () => { off(); clearTimeout(timer); };
  }, [core]);
  useEffect(() => core.onJobDone((d) => setAnalyzing((current) => (current === d.jobID ? null : current))), [core]);

  // 지도 받기… (ArchiveStore.estimateMapData): areas the offline map or hosted pack holds are taken at once;
  // the rest is asked first, with the Mac's confirmation. Route runs and map takes remember their trip here.
  const [selectedHop, setSelectedHop] = useState<{ has: boolean; reverts: boolean; mode?: string | null }>({ has: false, reverts: false });
  // A route being drawn (ArchiveStore.mapEditMode.isActive): the hop items rest, the drawing's own mode items wake.
  const [drawing, setDrawing] = useState(false);
  useEffect(() => {
    const on = (e: Event) => setDrawing(!!(e as CustomEvent).detail?.active);
    window.addEventListener("trailback:drawing", on);
    return () => window.removeEventListener("trailback:drawing", on);
  }, []);
  useEffect(() => {
    const on = (e: Event) => { const d = (e as CustomEvent).detail as { has: boolean; reverts?: boolean; mode?: string | null }; setSelectedHop({ has: d.has, reverts: !!d.reverts, mode: d.mode }); };
    window.addEventListener("trailback:hop", on);
    return () => window.removeEventListener("trailback:hop", on);
  }, []);
  const [mapQuestion, setMapQuestion] = useState<{ tripID: string; question: MapQuestion } | null>(null);
  const jobTrips = useRef(new Map<string, string>());
  // Whether the open trip's route has been worked out for it as it is now (trip.open), for the menu.
  const [openAnalysis, setOpenAnalysis] = useState<{ id: string; ready: boolean } | null>(null);
  const placeRef = useRef(place);
  placeRef.current = place;
  const startedJob = useCallback((jobID: string, tripID: string, canCancel = true) => {
    jobTrips.current.set(jobID, tripID);
    if (endedJobs.current.has(jobID)) return;
    setJob((current) => current ?? { jobID, activity: "", fraction: null, canCancel });
  }, []);
  const estimateMaps = useCallback((tripID: string, quietly = false) => {
    if (!core.supports("maps.estimate")) return;
    const showing = placeRef.current.kind === "trip" && placeRef.current.id === tripID;
    core.estimateMaps(tripID, quietly ? { quietly, asks: showing } : {}).then((r) => {
      if (r.jobID) startedJob(r.jobID, tripID);
      else if (r.question) setMapQuestion({ tripID, question: r.question });
      if (r.status) showDone(r.status);
    }).catch((e) => { if (!quietly) setFailure(failureOf(e)); });
  }, [core, startedJob, showDone]);
  const fetchMaps = useCallback((tripID: string) => {
    setMapQuestion(null); setFailure(null);
    core.fetchMaps(tripID, true).then(({ jobID }) => startedJob(jobID, tripID))
      .catch((e) => setFailure(failureOf(e)));
  }, [core, startedJob]);
  // A route run that left moves without a map offers them once; a take with thenAsk asks for the rest.
  useEffect(() => core.onJobDone((d) => {
    const tripID = jobTrips.current.get(d.jobID);
    jobTrips.current.delete(d.jobID);
    if (!tripID) return;
    if (d.question) setMapQuestion({ tripID, question: d.question });
    else if (d.offersMapData) estimateMaps(tripID, true);
  }), [core, estimateMaps]);
  // 경로 다시 찾기 with no offline map: the trip's area boxes would go to OpenStreetMap; asked first.
  const [publicServerAsk, setPublicServerAsk] = useState<string | null>(null);
  const analyze = useCallback((tripID: string, sends?: boolean) => {
    if (!core.supports("trip.analyze")) return;
    setFailure(null);
    core.analyzeTrip(tripID, sends).then(({ jobID, asksBeforeSending }) => {
      if (asksBeforeSending || !jobID) { if (asksBeforeSending) setPublicServerAsk(tripID); return; }
      setAnalyzing(jobID); setAnalyzingTrip(tripID);
      startedJob(jobID, tripID);
    }).catch((e) => setFailure(failureOf(e)));
  }, [core, startedJob]);

  // What each running job is, for the quit question: only work that copies files is asked about (CopyingWork).
  const jobKinds = useRef(new Map<string, "importing" | "rescanning" | "backup">());
  const runJob = useCallback(async (start: () => Promise<{ jobID: string }>, kind?: "importing" | "rescanning" | "backup") => {
    setFailure(null); setStatus("");
    try {
      const { jobID } = await start();
      if (kind) jobKinds.current.set(jobID, kind);
      if (!endedJobs.current.has(jobID)) setJob((current) => current ?? { jobID, activity: "", fraction: null, canCancel: false });
    } catch (e) {
      setFailure(failureOf(e));
    }
  }, []);
  // 보관함 백업… · 여행 받기… · 위치 기록 가져오기… · 여행 보내기…: the core's panel words, then the job.
  // 도로·선로·항로 자료 가져오기: the file first, then its source in a sheet.
  const [network, setNetwork] = useState<{ file: string; busy: boolean } | null>(null);
  // The Mac keeps this importer but has no menu entry for it (1.0 left it out of the screens); kept the same here.
  const pickNetwork = async () => {
    try {
      const file = await platform.pickFile({ title: "도로·선로·항로 자료 가져오기", message: "OpenStreetMap XML 파일을 고르세요.", extensions: ["osm", "xml"], saves: false });
      if (file) setNetwork({ file, busy: false });
    } catch (e) { setFailure(failureOf(e)); }
  };
  const fileJob = useCallback(async (kind: "backup" | "tripImport" | "evidence" | "tripExport", tripID?: string) => {
    try {
      const panel = await core.filePanel(kind, tripID);
      const path = await platform.pickFile(panel);
      if (!path) return;
      await runJob(() => kind === "backup" ? core.backupLibrary(path) : kind === "tripImport" ? core.importTrip(path)
        : kind === "evidence" ? core.importEvidence(path, tripID) : core.exportTrip(tripID!, path), kind === "backup" ? "backup" : undefined);
    } catch (e) {
      setFailure(failureOf(e));
    }
  }, [core, runJob]);
  // 위치 기록 가져오기 works the trip's route out again (it may ask before sending); 여행 받기 opens the trip.
  useEffect(() => core.onJobDone((d) => {
    if (d.outcome !== "done") return;
    if (d.analyzesTrip) analyze(d.analyzesTrip);
    if (d.tripID && !d.analyzesTrip) setPlace({ kind: "trip", id: d.tripID });
  }), [core, analyze]);
  const addFolder = useCallback(async () => {
    const path = await platform.pickFolder();
    if (path) await runJob(() => core.addSource(path), "importing");
  }, [core, runJob]);
  const rescan = useCallback((source: PhotoSource) => void runJob(() => core.rescanSource(source.id), "rescanning"), [core, runJob]);
  // Quitting (Ctrl+Q, the window's close button), as the Mac's requestQuit: an import or a backup asks first; a memo
  // still waiting for its pause is written; a route still being drawn has to be saved or cancelled first.
  const [quitAsk, setQuitAsk] = useState<"importing" | "rescanning" | "backup" | null>(null);
  const jobRef = useRef(job); jobRef.current = job;
  const drawingRef = useRef(false); drawingRef.current = drawing;
  const quitting = useRef(false);
  const discardMemos = useRef(false);
  const [unsavedMemo, setUnsavedMemo] = useState(false);
  const requestQuit = useCallback(async (why = "menu or Ctrl+Q") => {
    if (quitting.current) return;
    const current = jobRef.current;
    const work = current ? jobKinds.current.get(current.jobID) : undefined;
    if (work) { setQuitAsk(work); return; }
    const pending: Promise<unknown>[] = [];
    window.dispatchEvent(new CustomEvent("trailback:flush", { detail: { pending } }));
    if (drawingRef.current) { setStatus("지도에서 그리던 경로를 저장하거나 취소한 뒤 종료해주세요."); return; }
    // A memo whose write failed is not lost silently: 저장하지 않은 글이 있습니다 (the Mac's journal close confirmation).
    if ((await Promise.all(pending)).includes(false) && !discardMemos.current) { setUnsavedMemo(true); return; }
    await Promise.race([keepNowRef.current(), new Promise((r) => setTimeout(r, 400))]);
    quitting.current = true; quittingRef.current = true;
    void platform.quit(why);
  }, []);
  const requestQuitRef = useRef(requestQuit); requestQuitRef.current = requestQuit;
  const stopAndQuit = useCallback(async () => {
    setQuitAsk(null);
    setStatus("멈추는 중입니다 · 끝나면 Trailback를 종료합니다");
    const id = jobRef.current?.jobID;
    if (id) await core.cancelJob(id).catch(() => undefined);
    // The job's end clears `job`; the quit then comes back through the editors' checks.
    for (let i = 0; i < 300 && jobRef.current; i++) await new Promise((r) => setTimeout(r, 100));
    void requestQuitRef.current("after stopping a running job");
  }, [core]);
  useEffect(() => {
    let off: (() => void) | undefined, offOpen: (() => void) | undefined, gone = false;
    void platform.onCloseRequested(() => void requestQuitRef.current("window close button")).then((f) => { if (gone) f(); else off = f; }).catch(() => undefined);
    void platform.onOpenLibrary((path) => void openRef.current(path)).then((f) => { if (gone) f(); else offOpen = f; }).catch(() => undefined);
    return () => { gone = true; off?.(); offOpen?.(); };
  }, []);
  // 폴더 다시 연결… (ArchiveStore.relink): the folder's new place, checked file by file against the saved
  // hashes; photos not found stay in the library.
  const relink = useCallback(async (source: PhotoSource) => {
    const path = await platform.pickFolder("사진 폴더 다시 연결 · 원본 사진이 있는 새 위치를 고르세요");
    if (!path) return;
    setStatus("원본 파일을 확인하는 중…");
    try {
      await platform.allowDirectory(path);
      const result = await core.relinkSource(source.id, path);
      await reloadTrips();
      showDone(`사진 폴더를 다시 연결했습니다 · 저장된 파일 ${grouped(result.matched)}개 일치`);
    } catch (e) {
      setStatus("");
      setError(`사진 폴더를 다시 연결하지 못했습니다\n${(e as Error).message}`, detailOf(e).technical ?? "", detailOf(e).recovery ?? "none");
    }
  }, [core, reloadTrips, showDone]);

  const askTripRemoval = useCallback(async (trip: TripSummary) => {
    if (core.supports("trip.removal")) {
      try { setRemoving({ kind: "trip", id: trip.id, ...(await core.tripRemoval(trip.id)) }); } catch (e) { setError((e as Error).message, detailOf(e).technical ?? "", detailOf(e).recovery ?? "none"); }
      return;
    }
    setRemoving({ kind: "trip", id: trip.id, title: `‘${trip.title}’ 여행을 삭제할까요?`, action: "여행 삭제",
      message: "여행 목록에서 사라지고, 이 여행의 지도와 하루 기록도 더 이상 보이지 않습니다. "
        + `사진 ${grouped(trip.photoCount)}장은 보관함에 그대로 남고, 사진 원본도 바뀌지 않습니다. `
        + "삭제하기 전에 보관함 사본을 만들어 14일 동안 보관합니다." });
  }, [core]);
  const askFolderRemoval = useCallback(async (source: PhotoSource) => {
    try { setRemoving({ kind: "folder", id: source.id, ...(await core.sourceRemoval(source.id)) }); } catch (e) { setError((e as Error).message, detailOf(e).technical ?? "", detailOf(e).recovery ?? "none"); }
  }, [core]);

  const remove = useCallback(async (r: { kind: "trip" | "folder"; id: string }) => {
    setRemoving(null);
    try {
      const result = r.kind === "trip" ? await core.deleteTrip(r.id) : await core.removeSource(r.id);
      if (result.status) showDone(result.status);
      { const flag = (result as { analyzesTrip?: string | boolean }).analyzesTrip; const id = flag ? (typeof flag === "string" ? flag : place.kind === "trip" ? place.id : "") : ""; if (id) analyze(id); }
      const list = await reloadTrips();
      if (r.kind === "trip" && place.kind === "trip" && place.id === r.id) {
        const newest = [...list].sort((a, b) => b.start.localeCompare(a.start))[0];
        setPlace(newest ? { kind: "trip", id: newest.id } : { kind: "all" });
      }
      if (r.kind === "folder" && place.kind === "source" && place.id === r.id) setPlace({ kind: "all" });
    } catch (e) {
      setError(`${r.kind === "trip" ? "여행을 삭제하지" : "폴더를 빼지"} 못했습니다. ${(e as Error).message}`, detailOf(e).technical ?? "", detailOf(e).recovery ?? "none");
    }
  }, [core, reloadTrips, place, setPlace, showDone]);

  useEffect(() => {
    const title = library?.title ?? "Trailback";
    document.title = title;
    void platform.setWindowTitle(title).catch(() => {});
  }, [library]);

  const canEdit = !!library && core.supports("trip.draft") && core.supports("trip.save");
  const canDelete = !!library && core.supports("trip.delete");
  const canAddFolder = !!library && !job && !analyzing && core.supports("sources.add");
  const canRemoveFolder = !!library && !job && !analyzing && core.supports("sources.removal") && core.supports("sources.remove");
  const currentSource = place.kind === "source" ? summary?.sources.find((s) => s.id === place.id) : undefined;
  const currentTrip = place.kind === "trip" ? trips.find((t) => t.id === place.id) : undefined;
  const ready = coreState.state === "ready" && !opening;
  // The Mac's `store.isBusy` (canNavigate): an import, a backup or a route run on the task line. Commands that write
  // wait for it; browsing and correcting the open trip do not (canBrowse).
  const busy = !!job || !!analyzing;

  // JourneyApp's menu commands that work here. Others join as their screens arrive.
  const lastTrip = trips.find((t) => t.id === lastTripID) ?? [...trips].sort((a, b) => b.start.localeCompare(a.start))[0];
  const sep = { title: "", divider: true, run: () => {} };
  // JourneyApp's commands, with the same names and Ctrl where the Mac has ⌘. Only those whose screens exist.
  void pickNetwork; // no menu entry, as on the Mac
  const menus: Menu[] = [
    { title: "파일", items: [
      { title: "새 여행…", shortcut: "Ctrl+N", enabled: canEdit && !busy, run: () => setEditing({}) },
      { title: "새 보관함…", enabled: ready && core.supports("library.create"), run: () => void createLibrary() },
      { title: "보관함 열기…", shortcut: "Ctrl+O", enabled: ready, run: () => void chooseLibrary() },
      ...recentLibraries().filter((p) => p !== library?.path).slice(0, 5).map((p) => ({ title: `최근 보관함 · ${libraryName(p)}`, enabled: ready, run: () => void open(p) })),
      sep,
      { title: "사진 폴더 추가…", enabled: canAddFolder, run: () => void addFolder() },
      { title: "선택한 폴더 빼기…", enabled: canRemoveFolder && !!currentSource, run: () => currentSource && void askFolderRemoval(currentSource) },
      sep,
      { title: "폴더 상태 새로고침", shortcut: "Ctrl+R", enabled: !!library && !busy, run: () => void refreshFolders() },
      { title: "보관함 백업…", enabled: !!library && !busy && core.supports("library.backup"), run: () => void fileJob("backup") },
      { title: "여행 받기…", enabled: !!library && !busy && core.supports("trip.import"), run: () => void fileJob("tripImport") },
      sep,
      { title: "보관함 닫기", enabled: !!library && !busy, run: () => void closeLibrary() },
      sep,
      { title: "설정…", shortcut: "Ctrl+,", enabled: coreState.state === "ready", run: openSettings },
      sep,
      { title: "Trailback 종료", shortcut: "Ctrl+Q", run: () => void requestQuit("menu 종료") },
    ] },
    { title: "보기", items: [
      { title: showsInspector ? "✓ 사진 정보" : "사진 정보", shortcut: "Ctrl+I", enabled: !!library && core.supports("photo.info"), run: () => setShowsInspector(!showsInspector) },
      sep,
      { title: "지도에서 장소 찾기", shortcut: "Ctrl+F", enabled: !!currentTrip && core.supports("places.search"), run: () => sendCommand("findPlace") },
      { title: "지도 전체 보기", shortcut: "Ctrl+0", enabled: !!currentTrip, run: () => sendCommand("fitMap") },
      { title: "전체 지도", enabled: !!currentTrip, run: () => sendCommand("map:overview") },
      { title: "하루 지도", enabled: !!currentTrip, run: () => sendCommand("map:day") },
      { title: "함께 보기", enabled: !!currentTrip, run: () => sendCommand("map:both") },
      sep,
      { title: groupsRAW ? "✓ RAW+JPEG를 한 장으로 보기" : "RAW+JPEG를 한 장으로 보기", enabled: !!library && core.supports("photos.days"), run: () => setGroupsRAW(!groupsRAW) },
      sep,
      { title: "모든 사진으로 이동", shortcut: "Ctrl+1", enabled: !!library, run: () => setPlace({ kind: "all" }) },
      { title: "여행으로 이동", shortcut: "Ctrl+2", enabled: !!lastTrip, run: () => lastTrip && setPlace({ kind: "trip", id: lastTrip.id }) },
    ] },
    { title: "여행", items: [
      // While the route is being found this item stops the run.
      analyzing
        ? { title: "경로 찾기 멈추기", shortcut: "Ctrl+.", enabled: true, run: () => void core.cancelJob(analyzing).catch((e) => setStatus((e as Error).message)) }
        : { title: "경로 다시 찾기", shortcut: "Ctrl+Shift+R", enabled: !!currentTrip && !job && core.supports("trip.analyze"), run: () => currentTrip && analyze(currentTrip.id) },
      // The areas a trip needs are known once its route has been worked out for it as it is now.
      { title: "지도 받기…", enabled: !!currentTrip && core.supports("maps.estimate") && !busy && !mapQuestion
          && openAnalysis?.id === currentTrip.id && openAnalysis.ready, run: () => currentTrip && estimateMaps(currentTrip.id) },
      sep,
      { title: "선택한 이동", heading: true, run: () => {} },
      { title: "이동 수단", enabled: selectedHop.has && !drawing && !!currentTrip && core.supports("hop.setMode"), run: () => {},
        submenu: [
          ...([["Walking", "걷기", "1"], ["Road vehicle", "차량", "2"], ["Cycling", "자전거", "3"], ["Rail / transit", "기차·지하철", "4"], ["Flight", "비행기", "5"], ["Ferry", isEnglish ? "Ferry" : "배", "6"]] as const).map(([raw, title, n]) => ({
            title: `${selectedHop.mode === raw ? "✓ " : ""}${title}`, shortcut: `Ctrl+Alt+${n}`, run: () => sendCommand(`hop:mode:${raw}`) })),
          sep,
          { title: "모름으로 두기", shortcut: "Ctrl+Alt+0", run: () => sendCommand("hop:mode:none") },
        ] },
      { title: "경로 그리기", shortcut: "Ctrl+Shift+D", enabled: selectedHop.has && !drawing && !!currentTrip && core.supports("route.draft"), run: () => sendCommand("hop:draw") },
      { title: "자동 경로로 되돌리기", enabled: selectedHop.has && !drawing && selectedHop.reverts && core.supports("hop.revert"), run: () => sendCommand("hop:revert") },
      sep,
      { title: "경로 그리기", heading: true, run: () => {} },
      { title: "그리는 이동 수단", enabled: drawing, run: () => {},
        submenu: ([["Walking", "걷기"], ["Road vehicle", "차량"], ["Cycling", "자전거"], ["Unknown", "직선"]] as const).map(([raw, title], i) => ({
          title, shortcut: `Ctrl+Alt+${i + 1}`, run: () => sendCommand(`draw:mode:${raw}`) })) },
      sep,
      { title: "선택한 사진", heading: true, run: () => {} },
      { title: "시간 바꾸기", shortcut: "Ctrl+Shift+K", enabled: !!currentTrip && !!selectedPhotoID && core.supports("photo.setTime"), run: () => sendCommand("photo:time") },
      { title: !selectedPhotoID ? "사진 위치 옮기기" : menuPhotoCount > 1 ? `사진 ${menuPhotoCount}장 지도에서 위치 옮기기` : "지도에서 위치 옮기기", shortcut: "Ctrl+Shift+L", enabled: !!currentTrip && core.supports("photo.setPlaces"), run: () => sendCommand("photo:place") },
      { title: menuPhotoCount > 1 ? `사진 ${menuPhotoCount}장 일정에서 옮기기` : "일정에서 옮기기", enabled: !!currentTrip && !!selectedPhotoID && core.supports("itinerary.land"), run: () => sendCommand("photo:move") },
      { title: menuPhotoCount > 1 ? `사진 ${menuPhotoCount}장 여행에서 빼기` : "여행에서 빼기", enabled: !!currentTrip && !!selectedPhotoID && core.supports("trip.removePhotos"), run: () => sendCommand("photo:remove") },
      sep,
      { title: "이름·기간 편집…", enabled: canEdit && !!currentTrip && !busy, run: () => currentTrip && setEditing({ tripID: currentTrip.id }) },
      { title: "위치 기록 가져오기 (GPX·Google 타임라인)…", enabled: !!currentTrip && !busy && core.supports("evidence.import"), run: () => currentTrip && void fileJob("evidence", currentTrip.id) },
      sep,
      { title: "이전 날", shortcut: "Ctrl+[", enabled: !!currentTrip, run: () => sendCommand("previousDay") },
      { title: "다음 날", shortcut: "Ctrl+]", enabled: !!currentTrip, run: () => sendCommand("nextDay") },
      sep,
      { title: "책 만들기 (PDF)…", shortcut: "Ctrl+Shift+E", enabled: !!currentTrip && !busy && core.supports("book.render"),
        run: () => currentTrip && setBook({ tripID: currentTrip.id, title: currentTrip.title, day: localStorage.getItem(`trip.day.${currentTrip.id}`) ?? undefined }) },
      { title: "여행 보내기…", enabled: !!currentTrip && !busy && core.supports("trip.export"), run: () => currentTrip && void fileJob("tripExport", currentTrip.id) },
      sep,
      { title: "여행 삭제…", enabled: canDelete && !!currentTrip && !busy, run: () => currentTrip && void askTripRemoval(currentTrip) },
    ] },
    { title: "일기", items: [
      { title: "일기 쓰기", shortcut: "Ctrl+Alt+T", enabled: !!currentTrip && core.supports("journal.insert"), run: () => sendCommand("journal:write") },
      { title: "선택한 사진에서 새 묶음 시작", shortcut: "Ctrl+Alt+G", enabled: !!currentTrip && !!selectedPhotoID && core.supports("journal.runOptions"), run: () => sendCommand("journal:newRun") },
    ] },
    // The Mac's Help menu is empty; the log folder is how a Windows or Linux problem gets looked at.
    { title: "도움말", items: [
      { title: "로그 폴더 열기", enabled: true, run: () => void platform.logDir().then((d) => (d ? platform.reveal(d) : showDone("이 환경에는 로그 폴더가 없습니다"))).catch(() => showDone("로그 폴더를 열지 못했습니다")) },
    ] },
  ];

  let content;
  if (coreState.state === "failed") {
    content = (
      <div className="unavailable">
        <h2>핵심 프로그램을 시작하지 못했습니다</h2>
        <p className="supporting pre">{coreState.reason}</p>
        <button className="prominent" onClick={connect}>다시 시작</button>
      </div>
    );
  } else if ((coreState.state === "starting" || opening) && !ghost) {
    content = (
      <div className="unavailable">
        <div className="spinner" aria-hidden="true" />
        {opening && <p className="title3 supporting">{libraryName(opening)}</p>}
      </div>
    );
  } else if (!library && !ghost) {
    content = <Welcome note={status.startsWith("지난번에 연 보관함") ? status : undefined} notice={core.hello?.systemTimeZoneData === false ? "이 컴퓨터에 시간대 자료(tzdata)가 없어 보관함을 열 수 없습니다. 터미널에서 sudo apt install tzdata 를 실행한 뒤 다시 실행하세요." : undefined} recent={recentLibraries()} onOpenRecent={(p) => void open(p)} onOpen={chooseLibrary} onCreate={core.supports("library.create") ? createLibrary : undefined} />;
  } else {
    const shownLibrary = (library ?? ghost?.library)!;
    const sources = summary?.sources ?? [];
    const source = place.kind === "source" ? sources.find((s) => s.id === place.id) : undefined;
    let detail;
    if (currentTrip) {
      detail = (
        <TripView key={currentTrip.id} ghost={ghost && !library && ghost.tripID === currentTrip.id ? ghost : null} onSnapshot={library ? (snap) => keepSnapshot(library, trips, snap) : undefined} refresh={refresh} core={core} tripID={currentTrip.id} summary={currentTrip} dark={dark} onStatus={setTripNotice} onFailure={reportFailure}
          toolbar={{ analyzing: !!analyzing, needsAnalysis: !(openAnalysis?.id === currentTrip.id && openAnalysis.ready), busy: !!job, canAnalyze: core.supports("trip.analyze"), canBook: core.supports("book.render"), canEdit, inspectorShown: showsInspector, canInspect: core.supports("photo.info") }}
          onSelectPhoto={setSelectedPhotoID} onMenuPhotoCount={setMenuPhotoCount}
          onSettled={firstScreenDone}
          onOpened={(trip) => {
            setOpenLine(trip.line ? { id: trip.tripID, line: trip.line } : null);
            setOpenAnalysis({ id: trip.tripID, ready: trip.hasAnalysis && !trip.analysisIsStale });
          }} />
      );
    } else if (place.kind === "trip") {
      detail = <div className="unavailable"><h2>여행 선택</h2><p className="supporting">왼쪽 목록에서 여행을 고르세요</p></div>;
    } else if (core.supports("photos.days")) {
      detail = (
        <PhotoBrowser key={place.kind === "source" ? place.id : "all"} core={core} onMakeTrip={canEdit ? (photoID) => setEditing({ aroundPhotoID: photoID }) : undefined} watch={place.kind === "source" ? watch[place.id] : undefined} onToggleWatch={core.supports("sources.watch") ? (src, on) => void core.setWatch(src.id, on).then((r) => setWatch(Object.fromEntries(r.statuses.map((x) => [x.sourceID, x])))).catch((e) => showDone((e as Error).message)) : undefined} inspector={core.supports("photo.info") ? { shown: showsInspector } : undefined} title={source?.name ?? "모든 사진"} source={source}
          changedPhotoCount={summary?.changedPhotoCount ?? 0} unavailable={sources.filter((s) => !s.isAvailable)}
          onShowInTrip={(tripID) => setPlace({ kind: "trip", id: tripID })} refresh={refresh} groupsRAWCompanions={groupsRAW}
          onAddFolder={canAddFolder ? addFolder : undefined}
          importSelection={place.kind === "all" ? importSelection : null} onClearImportSelection={() => setImportSelection(null)}
          initialPhotoID={revealPhotoID} onSelectPhoto={setSelectedPhotoID} onRescan={core.supports("sources.rescan") ? rescan : undefined} busy={!!job}
          onRelink={!job && core.supports("sources.relink") ? (s: PhotoSource) => void relink(s) : undefined} />
      );
    } else {
      detail = <div className="unavailable"><h2>모든 사진</h2><p className="supporting">이 핵심 프로그램은 사진 목록을 아직 보여 주지 못합니다.</p></div>;
    }
    content = (
      <div className={ghost && !library ? "workspace ghost" : "workspace"} style={{ "--inspector-w": `${inspectorWidth}px` } as React.CSSProperties}>
        <Sidebar place={place} photoCount={summary?.photoCount ?? shownLibrary.photoCount}
          trips={trips.map((t) => (openLine?.id === t.id ? { ...t, line: openLine.line } : t))} sources={sources}
          onSelect={(p) => { if (!samePlace(p, place)) setPlace(p); }}
          onNewTrip={canEdit ? () => setEditing({}) : undefined}
          onEditTrip={canEdit ? (id) => setEditing({ tripID: id }) : undefined}
          onDeleteTrip={canDelete ? (id) => { const t = trips.find((x) => x.id === id); if (t) void askTripRemoval(t); } : undefined}
          onAddFolder={canAddFolder ? addFolder : undefined}
          watch={watch} onToggleWatch={core.supports("sources.watch") ? (src: PhotoSource, on: boolean) => void core.setWatch(src.id, on).then((r) => setWatch(Object.fromEntries(r.statuses.map((x) => [x.sourceID, x])))).catch((e) => showDone((e as Error).message)) : undefined}
          onRelinkFolder={!job && core.supports("sources.relink") ? (s: PhotoSource) => void relink(s) : undefined}
          onRescanFolder={!job && core.supports("sources.rescan") ? rescan : undefined}
          onRemoveFolder={canRemoveFolder ? (s) => void askFolderRemoval(s) : undefined}
          onWatchReport={core.supports("sources.watchReport") ? (s) => void core.watchReport(s.id).then((r) => { setReport(r); setShowsReport(true); }).catch((e) => showDone((e as Error).message)) : undefined}
          onReroute={core.supports("trip.analyze") ? analyze : undefined} analyzing={!!analyzing} analyzingTrip={analyzingTrip ?? refiningTrip} busy={!!job || !!analyzing}
          onStopRoute={analyzing ? () => void core.cancelJob(analyzing).catch((err) => setStatus((err as Error).message)) : undefined} />
        <main className="detail">{detail}</main>
        {showsInspector && core.supports("photo.info") && (
          <div className="inspector-resizer" role="separator" aria-orientation="vertical" aria-label="사진 정보 너비" tabIndex={0}
            aria-valuemin={260} aria-valuemax={360} aria-valuenow={inspectorWidth} aria-valuetext={`${inspectorWidth}포인트`}
            onPointerDown={dragInspector} onDoubleClick={() => setInspectorWidth(290)}
            onKeyDown={(e) => { if (e.key === "ArrowLeft") setInspectorWidth(inspectorWidth + 10); else if (e.key === "ArrowRight") setInspectorWidth(inspectorWidth - 10); else if (e.key === "Home") setInspectorWidth(260); else if (e.key === "End") setInspectorWidth(360); }} />
        )}
        {showsInspector && core.supports("photo.info") && (
          <PhotoInspector core={core} photoID={selectedPhotoID} tripID={currentTrip?.id}
            onSelectPhoto={(id) => { setImportSelection(null); setRevealPhotoID(id); setPlace({ kind: "all" }); }} />
        )}
      </div>
    );
  }

  return (
    <div className={`app ${dark ? "dark" : "light"}`}>
      <MenuBar menus={menus} />
      {content}
      {editing && (
        <TripEditor core={core} tripID={editing.tripID} aroundPhotoID={editing.aroundPhotoID} onClose={() => setEditing(null)}
          onSaved={async (id) => {
            setEditing(null);
            await reloadTrips();
            setPlace({ kind: "trip", id });
            // The new or changed trip's moves are found at once, so its itinerary has them.
            analyze(id);
          }} />
      )}
      {publicServerAsk && (
        <Dialog title="오프라인 지도가 연결되어 있지 않습니다" onCancel={() => setPublicServerAsk(null)} width={420}>
          <p className="supporting dialog-message">경로를 찾으려면 들른 곳과 이동 구간마다 그 둘레의 좌표 사각형(수백 m)을 OpenStreetMap 공개 서버(overpass-api.de)에 보냅니다. 서버는 이 PC의 IP 주소도 받습니다. 사진, 장소 이름, 시간은 보내지 않습니다. 보내지 않으면 지도가 없는 구간은 사진 순서대로 곧게 이어 그립니다.</p>
          <div className="dialog-buttons dialog-buttons-stacked">
            <button className="prominent" autoFocus onClick={() => { const id = publicServerAsk; setPublicServerAsk(null); analyze(id, true); }}>보내고 경로 찾기</button>
            <button onClick={() => { const id = publicServerAsk; setPublicServerAsk(null); analyze(id, false); }}>보내지 않고 경로 찾기</button>
            <button onClick={() => setPublicServerAsk(null)}>취소</button>
          </div>
        </Dialog>
      )}
      {network && <NetworkImportSheet file={network.file} busy={network.busy} onCancel={() => setNetwork(null)}
        onImport={(c) => { setNetwork({ ...network, busy: true }); core.importNetwork({ path: network.file, ...c }).then((r) => { setNetwork(null); showDone(r.status); if (r.warnings.length) setFailure({ message: r.warnings.join("\n") }); }).catch((e) => { setNetwork(null); setFailure(failureOf(e)); }); }} />}
      {mapQuestion && (
        <Dialog title={mapQuestion.question.title} onCancel={() => setMapQuestion(null)} width={420}>
          <p className="supporting dialog-message">{mapQuestion.question.message}</p>
          <div className="dialog-buttons">
            <button onClick={() => setMapQuestion(null)}>취소</button>
            <button className="prominent" autoFocus onClick={() => fetchMaps(mapQuestion.tripID)}>받기</button>
          </div>
        </Dialog>
      )}
      {unsavedMemo && (
        <Confirm title="저장하지 않은 글이 있습니다" message="일기를 저장하지 못했습니다. 저장한 내용과 이력은 그대로입니다. 계속 편집한 뒤 다시 종료하면 한 번 더 저장해 봅니다."
          action="버리고 종료" cancelLabel="계속 편집" destructive onCancel={() => setUnsavedMemo(false)}
          onConfirm={() => { discardMemos.current = true; setUnsavedMemo(false); void requestQuitRef.current("unsaved memo discarded"); }} />
      )}
      {quitAsk && (
        <Confirm title={quitAsk === "backup" ? "보관함을 백업하는 중입니다" : "사진을 가져오는 중입니다"}
          message={quitAsk === "backup" ? "멈추면 만들던 백업은 남지 않습니다. 보관함은 그대로입니다." : "멈추면 이미 가져온 사진은 보관함에 남습니다. 나머지는 ‘새 사진 가져오기’로 가져올 수 있습니다."}
          action="멈추고 종료" cancelLabel="계속" destructive onCancel={() => setQuitAsk(null)} onConfirm={() => void stopAndQuit()} />
      )}
      {removing && (
        <Confirm title={removing.title} message={removing.message} action={removing.action} destructive
          onCancel={() => setRemoving(null)} onConfirm={() => void remove(removing)} />
      )}
      {error && (
        <div className="alert" role="alertdialog" aria-label="오류">
          {error.split("\n").map((line, i) => <p key={i}>{line}</p>)}
          {errorTechnical && (
            <>
              <button className="disclosure" aria-expanded={showsTechnical} onClick={() => setShowsTechnical(!showsTechnical)}>
                <span className={`chevron ${showsTechnical ? "open" : ""}`} aria-hidden="true">›</span>기술 정보 보기</button>
              {showsTechnical && <pre className="report-issues selectable" style={{ fontFamily: "var(--mono, ui-monospace, Consolas, monospace)" }}>{errorTechnical}</pre>}
            </>
          )}
          <div className="alert-buttons">
            {errorRecovery === "openAnotherLibrary" && <button onClick={() => { setError(null); void chooseLibrary(); }}>다른 보관함 열기…</button>}
            {errorRecovery === "refreshFolders" && <button onClick={() => { setError(null); void refreshFolders(); }}>폴더 상태 새로고침</button>}
            {errorTechnical && <button onClick={() => void navigator.clipboard.writeText(errorTechnical).catch(() => undefined)}>기술 정보 복사</button>}
            <button className="prominent" onClick={() => setError(null)} autoFocus>확인</button>
          </div>
        </div>
      )}
      <ContextMenuHost />
      {book && <BookExport core={core} tripID={book.tripID} tripTitle={book.title} day={book.day} onClose={() => setBook(null)} />}
      {showsSettings && <Settings core={core} onClose={() => setShowsSettings(false)} />}
      {showsReport && report && (
        <ImportReport core={core} report={report} onClose={() => setShowsReport(false)}
          onShowPhoto={(photo) => { setShowsReport(false); setImportSelection(null); setRevealPhotoID(photo.photoID); setPlace({ kind: "all" }); }}
          onBrowseAdded={() => { setShowsReport(false); setImportSelection(report.addedPhotoIDs); setPlace({ kind: "all" }); }}
          onMakeTrip={canEdit ? () => { setShowsReport(false); setEditing({ aroundPhotoID: report.unassignedPhotoID ?? undefined }); } : undefined} />
      )}
      {library && (
        <StatusBar scenes={currentTrip ? sceneStatus : null} onScenes={(a) => void (a === "pause" ? core.scenesPause() : core.scenesResume()).then(setSceneStatus).catch(() => {})} job={job} status={status || (currentTrip ? tripNotice : "")} failure={failure}
          onCancel={job && core.supports("job.cancel") ? () => void core.cancelJob(job.jobID) : undefined}
          onShowReport={report ? () => setShowsReport(true) : undefined}
          onShowFailure={failure ? () => setError(failure.message + (failure.suggestion ? `\n${failure.suggestion}` : ""), failure.technical ?? "", failure.recovery ?? "none") : undefined} />
      )}
    </div>
  );
}
