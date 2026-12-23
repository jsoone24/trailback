import { tileDone } from "./timings";
import { useEffect, useRef, useState } from "react";
import type { Core } from "../core/api";
import { platform } from "../platform";

/**
 * Small thumbnails. The library keeps 640 px previews, and `day.photos` already says where each is: a tile shows that
 * file at once (the Mac reads the same file the moment a tile is on screen), with no wait for the core. `photo.thumbs`
 * makes (once) a 320 px copy of it, which later visits use, so a day of hundreds of photos moves less. Those copies
 * are asked for only after a tile has its picture and is on screen, a few at a time with a pause between, so the core
 * (which answers one call at a time) is never held for long behind them and a day switch is not made to wait.
 * A core without the method, or a photo without a preview, keeps the old file.
 */
const SIZE = 320;
const BATCH = 24;
const PAUSE = 200;
/** A tile still passing through the view (scrolling) asks for nothing: its picture is read once it has been on screen this long. */
const DWELL = 40;
/** At most this many of the library's own previews (640 px, 100 KB or more each) are being read by the web view at once. */
const LOADS = 12;

/** A place among the previews being read: `start` runs when one is free; `end` gives it back (once, whatever came first). */
class Slot {
  private state: "waiting" | "running" | "ended" = "waiting";
  constructor(private readonly start: () => void) {}
  static running = 0;
  static queue: Slot[] = [];
  static take(start: () => void): Slot {
    const slot = new Slot(start);
    if (Slot.running < LOADS) slot.run(); else Slot.queue.push(slot);
    return slot;
  }
  private run() { this.state = "running"; Slot.running++; this.start(); }
  /** Gives up a place not yet had (a tile that left the view); one being read is kept until it ends. */
  get over() { return this.state === "ended"; }
  cancel() { if (this.state === "waiting") this.end(); }
  end() {
    if (this.state === "ended") return;
    if (this.state === "running") { Slot.running--; const next = Slot.queue.shift(); if (next) next.run(); }
    else Slot.queue = Slot.queue.filter((q) => q !== this);
    this.state = "ended";
  }
}

const allowed = new Set<string>();
/** The web view reads only folders it was told about; the small copies live in the core's preview folder. */
async function allowFolders(paths: Iterable<string | null>) {
  const dirs = new Set<string>();
  for (const p of paths) { if (p) dirs.add(p.replace(/[\\/][^\\/]+$/, "")); }
  await Promise.all([...dirs].filter((d) => !allowed.has(d)).map((d) => platform.allowDirectory(d).then(() => { allowed.add(d); }).catch(() => {})));
}

let bound: Core | null = null;
const done = new Map<string, string | null>();
const waiting = new Map<string, Array<(path: string | null) => void>>();
let timer: ReturnType<typeof setTimeout> | null = null;
let running = false;

export function bindThumbs(core: Core) { if (bound !== core) { bound = core; done.clear(); } }

/** One batch at a time, the oldest asked first (the tiles that were on screen first), with a pause between batches. */
function flush() {
  timer = null;
  if (running) return;
  const core = bound;
  const ids = [...waiting.keys()].slice(0, BATCH);
  if (ids.length === 0) return;
  const callbacks = new Map(ids.map((id) => [id, waiting.get(id)!] as const));
  ids.forEach((id) => waiting.delete(id));
  const settle = (paths: Map<string, string | null>) => {
    for (const id of ids) {
      const path = paths.get(id) ?? null;
      done.set(id, path);
      callbacks.get(id)?.forEach((f) => f(path));
    }
  };
  const next = () => { running = false; if (waiting.size > 0 && !timer) timer = setTimeout(flush, PAUSE); };
  if (!core || !core.supports("photo.thumbs")) { settle(new Map()); next(); return; }
  running = true;
  core.photoThumbs(ids, SIZE).then(
    async (r) => {
      const paths = new Map(r.thumbs.map((t) => [t.photoID, t.path ?? null] as const));
      await allowFolders(paths.values());
      settle(paths);
    },
    () => settle(new Map()),
  ).finally(next);
}

function ask(photoID: string, f: (path: string | null) => void) {
  if (done.has(photoID)) { f(done.get(photoID) ?? null); return; }
  const list = waiting.get(photoID);
  if (list) list.push(f); else waiting.set(photoID, [f]);
  if (!timer && !running) timer = setTimeout(flush, PAUSE);
}

export function Thumb({ photoID, fallback, loading, alt = "" }: { photoID: string; fallback?: string; loading?: "lazy"; alt?: string }) {
  const ref = useRef<HTMLImageElement>(null);
  // The small copy when it is already there; otherwise the library's own preview, once the tile has stayed on screen.
  const [path, setPath] = useState<string | null | undefined>(done.has(photoID) ? done.get(photoID) : undefined);
  const [loaded, setLoaded] = useState(false);
  const [go, setGo] = useState(done.has(photoID));
  const slot = useRef<Slot | null>(null);
  const release = () => { slot.current?.end(); slot.current = null; };
  useEffect(() => { setLoaded(false); setPath(done.has(photoID) ? done.get(photoID) : undefined); setGo(done.has(photoID)); return release; }, [photoID]);
  // A tile with only the 640 px preview waits until it has been on screen for DWELL ms (a tile scrolled past asks for nothing),
  // then for a free place among the previews being read.
  useEffect(() => {
    if (go || done.has(photoID)) { if (!go) setGo(true); return; }
    const el = ref.current;
    let timer: ReturnType<typeof setTimeout> | null = null;
    const begin = () => { slot.current = Slot.take(() => setGo(true)); };
    if (!el || typeof IntersectionObserver === "undefined") { begin(); return () => slot.current?.cancel(); }
    const seen = new IntersectionObserver((entries) => {
      const on = entries.some((e) => e.isIntersecting);
      if (!on) slot.current?.cancel();
      if (on && !timer && (!slot.current || slot.current.over)) timer = setTimeout(() => { timer = null; seen.disconnect(); begin(); }, DWELL);
      if (!on && timer) { clearTimeout(timer); timer = null; }
    }, { rootMargin: "60px" });
    seen.observe(el);
    return () => { if (timer) clearTimeout(timer); seen.disconnect(); slot.current?.cancel(); };
  }, [photoID, go]);
  // The small copy is made for the next visit once this tile shows its picture and is on screen; what is on screen now stays as it is
  // (swapping a picture for a smaller one under the viewer's eye costs a decode and a flicker).
  useEffect(() => {
    // With no preview file at all (a library without its thumbnails) the core makes the small copy from the original, as soon as the tile is on screen.
    if ((!loaded && fallback) || done.has(photoID)) return;
    const el = ref.current;
    let cancelled = false;
    const start = () => ask(photoID, (p) => { if (cancelled || fallback) return; if (p) { setGo(true); setPath(p); } else setBroken(true); });
    if (!el || typeof IntersectionObserver === "undefined") { start(); return () => { cancelled = true; }; }
    const seen = new IntersectionObserver((entries) => {
      if (entries.some((e) => e.isIntersecting)) { seen.disconnect(); start(); }
    }, { rootMargin: "300px" });
    seen.observe(el);
    return () => { cancelled = true; seen.disconnect(); };
  }, [photoID, loaded, fallback]);
  const [broken, setBroken] = useState(false);
  useEffect(() => setBroken(false), [photoID]);
  // A small copy the OS cleared away: forget it and show the library's own preview instead.
  const failed = () => { release(); if (path && path !== fallback) { done.delete(photoID); setPath(null); } else setBroken(true); };
  const use = broken || !go ? undefined : (path ?? fallback);
  if (broken && !fallback) return <span className="photo-missing" aria-hidden="true" />;
  return <img ref={ref} src={use ? platform.fileUrl(use) : undefined} alt={alt} loading={loading} decoding="async" draggable={false} onLoad={() => { release(); setLoaded(true); tileDone(); }} onError={failed} />;
}

/**
 * The same for an <img> made by hand (the map's photo markers): its `src` is set from the small copy once the
 * marker is on the part of the map that shows, so a trip of hundreds of groups reads only what is in view.
 * Returns what undoes the wait.
 */
export function loadThumb(img: HTMLImageElement, photoID: string, fallback: string | undefined, root: Element | null): () => void {
  const use = (path: string | null) => { const file = path ?? fallback; if (file) img.src = platform.fileUrl(file); };
  if (done.has(photoID)) { use(done.get(photoID) ?? null); return () => {}; }
  let cancelled = false;
  let seen: IntersectionObserver | null = null;
  // The preview shows at once; the small copy is made behind it for the next time.
  const warm = () => ask(photoID, () => {});
  let held: Slot | null = null;
  const give = () => { held?.end(); held = null; };
  // A marker's own preview waits for a free place among those being read, and is given back when it has loaded.
  const show = () => {
    if (!fallback) return;
    held = Slot.take(() => { img.addEventListener("load", give, { once: true }); img.addEventListener("error", give, { once: true }); img.src = platform.fileUrl(fallback); });
  };
  if (typeof IntersectionObserver === "undefined") { if (fallback) show(); else ask(photoID, (p) => { if (!cancelled) use(p); }); return () => { cancelled = true; }; }
  seen = new IntersectionObserver((entries) => {
    if (entries.some((e) => e.isIntersecting)) {
      seen?.disconnect();
      if (fallback) { show(); img.addEventListener("load", warm, { once: true }); }
      else ask(photoID, (p) => { if (!cancelled) use(p); });
    }
  }, { root, rootMargin: "120px" });
  seen.observe(img);
  return () => { cancelled = true; seen?.disconnect(); img.removeEventListener("load", warm); give(); };
}
