import { invoke, convertFileSrc } from "@tauri-apps/api/core";
import { listen } from "@tauri-apps/api/event";
import { documentDir, homeDir, join } from "@tauri-apps/api/path";
import { getCurrentWindow } from "@tauri-apps/api/window";
import { open, save } from "@tauri-apps/plugin-dialog";
import { openPath, openUrl, revealItemInDir } from "@tauri-apps/plugin-opener";
import type { CoreTransport, Platform } from "./types";

/**
 * Where a save dialog starts. Windows remembers the last folder itself; on Linux a bare file name opens the dialog in the
 * working directory, which inside an AppImage is its read-only mount, so start in Documents (or the home folder).
 */
async function saveStart(name: string): Promise<string> {
  if (!/Linux/i.test(navigator.userAgent) || /^([/\\]|[A-Za-z]:)/.test(name)) return name;
  try { return await join(await documentDir().catch(() => homeDir()), name); } catch { return name; }
}

/** trailbackd runs as a child of the Rust shell (src-tauri/src/core.rs), which only passes lines through. */
class TauriCore implements CoreTransport {
  async start() { await invoke("core_start", { language: (navigator.languages?.[0] ?? navigator.language ?? "ko").toLowerCase().startsWith("en") ? "en" : "ko" }); }
  async send(line: string) { await invoke("core_send", { line }); }
  async stop() { await invoke("core_stop"); }
  onLine(listener: (line: string) => void) {
    const off = listen<string>("core://line", (event) => listener(event.payload));
    return () => { void off.then((f) => f()); };
  }
  onExit(listener: (code: number | null, detail: string) => void) {
    const off = listen<{ code: number | null; detail: string }>("core://exit", (event) =>
      listener(event.payload.code, event.payload.detail));
    return () => { void off.then((f) => f()); };
  }
}

// A refused or failed open is told on the status line instead of vanishing (the capability file is a quiet gate).
function reported<T>(p: Promise<T>, what: "file" | "folder" | "link"): Promise<T> {
  return p.catch((e) => {
    const en = (navigator.languages?.[0] ?? navigator.language ?? "ko").toLowerCase().startsWith("en");
    // The system's own text (launcher environment, escaped paths) goes to the log; the status line says what the owner can act on.
    console.warn("open failed:", e);
    const text = en
      ? { file: "Could not open the file: no app is set up to open it.", folder: "Could not show the folder: this system has no file manager.", link: "Could not open the link: no browser is set up." }
      : { file: "파일을 열지 못했습니다. 이 파일을 열 프로그램이 없습니다.", folder: "폴더를 열지 못했습니다. 이 환경에는 파일 관리자가 없습니다.", link: "링크를 열지 못했습니다. 기본 브라우저가 설정되어 있지 않습니다." };
    // Refused by the app's own list of openable types: say so, not "no app".
    const refused = /not allowed|forbidden|scope/i.test(String(e));
    const blocked = en ? "Could not open the file: this file type is not allowed to open from Trailback." : "파일을 열지 못했습니다. 이 형식은 Trailback에서 열 수 없습니다.";
    window.dispatchEvent(new CustomEvent("trailback:status", { detail: what === "file" && refused ? blocked : text[what] }));
    throw e;
  });
}

export function tauriPlatform(): Platform {
  return {
    name: "tauri",
    core: new TauriCore(),
    openSettingsWindow: () => invoke("open_settings_window"),
    desktopPrefersDark: () => invoke<boolean>("desktop_prefers_dark"),
    fileUrl: (path) => convertFileSrc(path),
    allowDirectory: (path) => invoke("allow_directory", { path }),
    async pickFolder(title = "사진 폴더 추가") {
      const picked = await open({ directory: true, multiple: false, title });
      return typeof picked === "string" ? picked : null;
    },
    async pickNewLibrary() {
      const picked = await save({ title: "Trailback 보관함 만들기", defaultPath: await saveStart("Travel Archive.trailback") });
      if (!picked) return null;
      return /\.trailback$/i.test(picked) ? picked : `${picked}.trailback`;
    },
    quit: (reason) => invoke<void>("quit_app", { reason }),
    onCloseRequested: (handler) => getCurrentWindow().onCloseRequested((event) => { event.preventDefault(); handler(); }),
    onOpenLibrary: (listener) => listen<string>("trailback://open-library", (e) => listener(e.payload)),
    onFileDrop: (listener) => getCurrentWindow().onDragDropEvent((event) => {
      if (event.payload.type === "drop") listener(event.payload.paths, event.payload.position.x / window.devicePixelRatio, event.payload.position.y / window.devicePixelRatio);
    }),
    setWindowTitle: (title) => getCurrentWindow().setTitle(title),
    reveal: (path) => reported(revealItemInDir(path), "folder"),
    logDir: () => invoke<string | null>("core_log_dir"),
    logTiming: (line) => { void invoke<void>("timing_log", { line }).catch(() => undefined); },
    openFile: (path) => reported(openPath(path), "file"),
    openUrl: (url) => reported(openUrl(url), "link"),
    async pickSaveFile(defaultName, filter) {
      // Scripted test builds only; the shipped installer answers null.
      const scripted = await invoke<string | null>("test_save_path").catch(() => null);
      if (scripted) return scripted;
      const picked = await save({ defaultPath: await saveStart(defaultName), filters: [filter] });
      return picked ?? null;
    },
    async pickFile(panel) {
      // Windows dialogs have no message line: the title carries the panel's name.
      const filters = panel.extensions.length > 0 ? [{ name: panel.title, extensions: panel.extensions }] : undefined;
      if (panel.saves) {
        const picked = await save({ title: panel.title, defaultPath: panel.suggestedName ? await saveStart(panel.suggestedName) : undefined, filters });
        if (!picked) return null;
        const ext = panel.extensions[0];
        return ext && !panel.extensions.some((e) => picked.toLowerCase().endsWith(`.${e.toLowerCase()}`)) ? `${picked}.${ext}` : picked;
      }
      const picked = await open({ title: panel.title, multiple: false, filters });
      return typeof picked === "string" ? picked : null;
    },
    startupLibrary: () => invoke<string | null>("startup_library"),
    libraryStamp: (path) => invoke<string | null>("library_stamp", { path }),
    writeTempFile: (name, bytes) => invoke<string>("write_temp_file", bytes, { headers: { "x-file-name": encodeURIComponent(name) } }),
    async pickLibrary() {
      // A library is a folder named *.trailback (older ones *.journeylibrary).
      const picked = await open({ directory: true, multiple: false, title: "보관함 열기" });
      return typeof picked === "string" ? picked : null;
    },
  };
}
