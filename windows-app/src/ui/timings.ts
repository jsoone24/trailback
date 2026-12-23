import type { Core } from "../core/api";
import { platform } from "../platform";

/**
 * Milliseconds since the page started, written to the app's local timing log (names and times only; never a path, a
 * place or a photo). With it a slow start can be read from the log instead of by counting seconds.
 */
export function mark(name: string) {
  platform.logTiming(`mark ${name} at ${Math.round(performance.now())} ms`);
}

let tilesLoaded = 0;
let tileQuiet: ReturnType<typeof setTimeout> | null = null;
/** A picture tile finished loading: the first one, and the count once no more arrive for a second, are marked. */
export function tileDone() {
  tilesLoaded += 1;
  if (tilesLoaded === 1) mark("first picture loaded");
  if (tileQuiet) clearTimeout(tileQuiet);
  tileQuiet = setTimeout(() => { tileQuiet = null; mark(`pictures quiet after ${tilesLoaded} loaded`); }, 1000);
}

/** The part of a job's status line that says which step it is on ("경로 찾는 중 3/7"), as numbers alone: the line itself names the trip. */
function stepOf(activity: string): string | null {
  const found = activity.match(/(?:경로 찾는 중|Finding routes?) (\d+)\/(\d+)/);
  return found ? `${found[1]}/${found[2]}` : null;
}

/** Marks when a job begins, each step of a route calculation, and its end, so a long one can be read step by step. */
export function markJobs(core: Pick<Core, "onJobProgress" | "onJobDone">): () => void {
  const running = new Map<string, { number: number; began: number; step: string | null }>();
  let count = 0;
  const offProgress = core.onJobProgress((p) => {
    const step = stepOf(p.activity);
    let job = running.get(p.jobID);
    if (!job) { job = { number: ++count, began: performance.now(), step: null }; running.set(p.jobID, job); mark(`job ${job.number} began`); }
    if (step && step !== job.step) { job.step = step; mark(`job ${job.number} route step ${step}`); }
  });
  const offDone = core.onJobDone((d) => {
    const job = running.get(d.jobID);
    if (!job) return;
    running.delete(d.jobID);
    mark(`job ${job.number} ${d.outcome} after ${Math.round(performance.now() - job.began)} ms`);
  });
  return () => { offProgress(); offDone(); };
}
