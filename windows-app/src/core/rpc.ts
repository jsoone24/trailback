import type { CoreTransport } from "../platform";

/** The protocol this screen speaks (`RPC.protocolVersion` in Sources/TrailbackService/RPC.swift). */
export const PROTOCOL_VERSION = 1;

export class CoreError extends Error {
  constructor(readonly code: number, readonly kind: string, message: string,
    /** error.data: what to try, the system's own text (the Mac's 기술 정보), and the one recovery the screen can offer. */
    readonly detail: { suggestion?: string; technical?: string; recovery?: string } = {},
    /** The call that failed, for the status line's "what could not be done" (core/failureWords.ts). */
    readonly method = "", readonly params?: unknown) { super(message); }
}

/**
 * A Mac records a Korean name decomposed (NFD: the jamo apart); the screen shows it composed, as the Mac does.
 * Everything the core sends is composed here except what is a place on disk or an identifier: a path goes back to
 * the core as it was spelled, and a composed spelling would not open the same file.
 */
const keepsSpelling = /path|url|uri|file$|folder$|root$|bookmark|digest|hash|token|^id$|id$|ids$|key$/i;
export function shownNames<T>(value: T, key = ""): T {
  if (typeof value === "string") return (keepsSpelling.test(key) ? value : value.normalize("NFC")) as T;
  if (Array.isArray(value)) return value.map((v) => shownNames(v, key)) as T;
  if (value && typeof value === "object") {
    const out: Record<string, unknown> = {};
    for (const [k, v] of Object.entries(value as Record<string, unknown>)) out[k] = shownNames(v, k);
    return out as T;
  }
  return value;
}

type Pending = { resolve: (value: unknown) => void; reject: (error: Error) => void; method: string; params?: unknown };

/**
 * JSON-RPC 2.0 over trailbackd's lines: matches answers to requests by id and hands notifications
 * (messages without an id) to whoever listens for that method.
 */
/** Where the lengths of slow calls go (the app's local timing log): the method's name and milliseconds, never what it carried. */
let timingSink: ((line: string) => void) | null = null;
const sentAt = new Map<number, number>();
const SLOW_MS = 100;
export function setTimingSink(sink: ((line: string) => void) | null) { timingSink = sink; }

export class CoreClient {
  private nextID: number;
  private pending = new Map<number, Pending>();
  private notifications = new Map<string, Set<(params: any) => void>>();
  private exitListeners = new Set<(detail: string) => void>();
  private handlers = new Map<string, (params: any) => Promise<unknown>>();

  /**
   * `window` clients share one trailbackd with the main window: their request ids start far above the main one's, and
   * they leave the core's own requests (map.snapshot) to the main window.
   */
  constructor(private readonly transport: CoreTransport, private readonly secondary = false) {
    // A page loaded again (F5) talks to the core that is already running, which takes a trip.open numbered below one it has
    // answered for a trip left behind: the numbers go on from the clock, ten a second, so a later page's are always higher.
    this.nextID = (secondary ? 1_000_000_000 : 0) + (Math.floor(Date.now() / 100) % 900_000_000) + 1;
    transport.onLine((line) => this.receive(line));
    transport.onExit((code, detail) => {
      const message = detail.trim() || `trailbackd stopped (${code ?? "signal"}).`;
      // The requests that had no answer when the core stopped: the quickest clue to what it was doing.
      this.unanswered = Array.from(new Set(Array.from(this.pending.values(), (p) => p.method)));
      if (this.unanswered.length) console.error(`core stopped with no answer to: ${this.unanswered.join(", ")}`);
      for (const [, p] of this.pending) p.reject(new CoreError(-32099, "coreStopped", message));
      this.pending.clear();
      this.exitListeners.forEach((l) => l(message));
    });
  }

  start() { return this.transport.start(); }

  request<T>(method: string, params?: unknown): Promise<T> {
    const id = this.nextID++;
    const message: Record<string, unknown> = { jsonrpc: "2.0", id, method };
    if (params !== undefined) message.params = params;
    (globalThis as { __trailbackCalls?: string[] }).__trailbackCalls?.push(`${method} ${(params as { day?: string } | undefined)?.day ?? ""}`.trim()); // the e2e checks count calls
    const times = (globalThis as { __trailbackTimes?: Record<number, { method: string; sent: number; done?: number }> }).__trailbackTimes;
    if (times) times[id] = { method, sent: performance.now() };
    if (timingSink) sentAt.set(id, performance.now());
    return new Promise<T>((resolve, reject) => {
      this.pending.set(id, { resolve: resolve as (v: unknown) => void, reject, method, params });
      this.transport.send(JSON.stringify(message)).catch((error) => {
        this.pending.delete(id);
        reject(error instanceof Error ? error : new Error(String(error)));
      });
    });
  }

  on(method: string, listener: (params: any) => void) {
    let set = this.notifications.get(method);
    if (!set) this.notifications.set(method, (set = new Set()));
    set.add(listener);
    return () => { set!.delete(listener); };
  }

  /**
   * Answers requests trailbackd sends to the screen (ids are strings starting "core-", so they never meet
   * the screen's own numeric ids), e.g. map.snapshot while a book is made.
   */
  handle(method: string, handler: (params: any) => Promise<unknown>) {
    this.handlers.set(method, handler);
    return () => { if (this.handlers.get(method) === handler) this.handlers.delete(method); };
  }

  private answer(id: unknown, method: string, params: unknown) {
    const handler = this.handlers.get(method);
    const reply = (body: Record<string, unknown>) => this.transport.send(JSON.stringify({ jsonrpc: "2.0", id, ...body })).catch(() => undefined);
    if (!handler) { void reply({ error: { code: -32601, message: `Unknown method: ${method}` } }); return; }
    handler(params).then((result) => reply({ result }),
      (error) => reply({ error: { code: -32000, message: error instanceof Error ? error.message : String(error) } }));
  }

  /** The methods still waiting for an answer when the core last stopped. */
  unanswered: string[] = [];

  onExit(listener: (detail: string) => void) {
    this.exitListeners.add(listener);
    return () => { this.exitListeners.delete(listener); };
  }

  private receive(line: string) {
    let message: any;
    try { message = JSON.parse(line); } catch { console.warn("trailbackd wrote a line that is not JSON:", line.slice(0, 200)); return; }
    // A request from the core: it has both a method and an id.
    if (typeof message.method === "string" && message.id !== undefined && message.id !== null) {
      if (!this.secondary) this.answer(message.id, message.method, message.params);
      return;
    }
    if (message.id === undefined || message.id === null) {
      if (typeof message.method === "string") this.notifications.get(message.method)?.forEach((l) => l(message.params));
      else if (message.error) console.warn("trailbackd:", message.error.message);
      return;
    }
    const pending = this.pending.get(message.id);
    if (!pending) return;
    this.pending.delete(message.id);
    const began = sentAt.get(message.id);
    if (began !== undefined) { sentAt.delete(message.id); const took = performance.now() - began; if (took >= SLOW_MS) timingSink?.(`rpc ${pending.method} ${Math.round(took)} ms (sent at ${Math.round(began)} ms)`); }
    const timed = (globalThis as { __trailbackTimes?: Record<number, { done?: number }> }).__trailbackTimes?.[message.id];
    if (timed) timed.done = performance.now();
    if (message.error) {
      const e = message.error;
      pending.reject(new CoreError(e.code ?? -32000, e.data?.kind ?? "core", e.message ?? "알 수 없는 오류",
        { suggestion: e.data?.suggestion, technical: e.data?.technical, recovery: e.data?.recovery }, pending.method, pending.params));
    } else {
      pending.resolve(shownNames(message.result));
    }
  }
}
