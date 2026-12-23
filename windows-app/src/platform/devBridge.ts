import type { CoreTransport, Platform } from "./types";

/**
 * For working on the screen in an ordinary browser: the Vite dev server (dev/vite-core-bridge.ts) runs
 * trailbackd (or the mock core) and passes lines over its own WebSocket. Not part of the app.
 */
type HotChannel = {
  send(event: string, data?: unknown): void;
  on(event: string, cb: (data: any) => void): void;
  off?(event: string, cb: (data: any) => void): void;
};

function hot(): HotChannel {
  const channel = (import.meta as any).hot as HotChannel | undefined;
  if (!channel) throw new Error("The dev bridge needs the Vite dev server.");
  return channel;
}

class BridgeCore implements CoreTransport {
  private lines = new Set<(line: string) => void>();
  private exits = new Set<(code: number | null, detail: string) => void>();
  private started: Promise<void> | null = null;

  constructor() {
    hot().on("trailbackd:line", (line: string) => this.lines.forEach((l) => l(line)));
    hot().on("trailbackd:exit", (e: { code: number | null; detail: string }) => {
      this.started = null;
      this.exits.forEach((l) => l(e.code, e.detail));
    });
  }
  start() {
    if (!this.started) {
      this.started = new Promise<void>((resolve) => {
        const ready = () => { hot().off?.("trailbackd:ready", ready); resolve(); };
        hot().on("trailbackd:ready", ready);
        hot().send("trailbackd:start");
      });
    }
    return this.started;
  }
  async send(line: string) { hot().send("trailbackd:send", line); }
  async stop() { hot().send("trailbackd:stop"); this.started = null; }
  onLine(listener: (line: string) => void) { this.lines.add(listener); return () => { this.lines.delete(listener); }; }
  onExit(listener: (code: number | null, detail: string) => void) { this.exits.add(listener); return () => { this.exits.delete(listener); }; }
}

export function devBridgePlatform(): Platform {
  return {
    name: "dev-bridge",
    core: new BridgeCore(),
    fileUrl: (path) => `/@trailback-file?path=${encodeURIComponent(path)}`,
    // The app's own answer takes a turn of the shell, never none: a screen that is wrong for that moment must show here too.
    async allowDirectory(path) { hot().send("trailbackd:allow", path); await new Promise((r) => setTimeout(r, 60)); },
    async pickFolder(title = "사진 폴더 경로") { return window.prompt(title, "C:/Users/x/Pictures/Trip") || null; },
    async pickNewLibrary() { return window.prompt("새 보관함 경로", "C:/Users/x/Travel Archive.trailback") || null; },
    async quit() { window.close(); },
    async onCloseRequested() { return () => {}; },
    async onOpenLibrary() { return () => {}; },
    async onFileDrop() { return () => {}; },
    async setWindowTitle(title) { document.title = title; },
    async reveal(path) { console.info("reveal", path); },
    async logDir() { return null; },
    logTiming() {},
    async openUrl(url) { window.open(url, "_blank"); },
    async openFile(path) { window.open(`/@trailback-file?path=${encodeURIComponent(path)}`, "_blank"); },
    async pickFile(panel) {
      return window.prompt(`${panel.title}\n${panel.message}`, panel.saves ? `C:/Users/x/Documents/${panel.suggestedName ?? ""}` : "C:/Users/x/Downloads/record.gpx") || null;
    },
    async pickSaveFile(defaultName) { return window.prompt("저장할 경로", `C:/Users/x/Documents/${defaultName}`) || null; },
    writeTempFile(name, bytes) {
      return new Promise<string>((resolve, reject) => {
        const done = (r: { name: string; path?: string; error?: string }) => {
          if (r.name !== name) return;
          hot().off?.("trailbackd:wroteTemp", done);
          if (r.path) resolve(r.path); else reject(new Error(r.error ?? "write failed"));
        };
        hot().on("trailbackd:wroteTemp", done);
        let binary = ""; for (const b of bytes) binary += String.fromCharCode(b);
        hot().send("trailbackd:writeTemp", { name, base64: btoa(binary) });
      });
    },
    libraryStamp(path) {
      return new Promise<string | null>((resolve) => {
        const done = (r: { path: string; stamp: string | null }) => { if (r.path !== path) return; hot().off?.("trailbackd:stamp", done); resolve(r.stamp); };
        hot().on("trailbackd:stamp", done);
        hot().send("trailbackd:stampOf", path);
      });
    },
    async startupLibrary() { return new URLSearchParams(location.search).get("library"); },
    async pickLibrary() { return window.prompt("보관함 폴더 경로", (import.meta as any).env?.VITE_LIBRARY ?? "") || null; },
  };
}
