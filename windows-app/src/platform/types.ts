/**
 * Everything the screen needs from the desktop shell. Only files under `src/platform/` may import
 * Tauri; moving to Electron (for Linux) means writing one more implementation of this interface.
 */
export interface CoreTransport {
  /** Starts trailbackd if it is not running. Resolves once it can take lines. */
  start(): Promise<void>;
  /** Writes one JSON-RPC message (without the newline). */
  send(line: string): Promise<void>;
  /** Each line trailbackd writes on standard output. */
  onLine(listener: (line: string) => void): () => void;
  /** trailbackd stopped (crashed or was stopped). `detail` is its last words on standard error. */
  onExit(listener: (code: number | null, detail: string) => void): () => void;
  stop(): Promise<void>;
}

/** files.panel: the Mac panel's words and file types. */
export interface FilePanel { title: string; message: string; suggestedName?: string; extensions: string[]; saves: boolean }

export interface Platform {
  readonly name: "tauri" | "dev-bridge";
  /** Opens 설정 as a window of its own (the Mac's Settings scene). Absent where the screen has one window: 설정 is a sheet then. */
  openSettingsWindow?(): Promise<void>;
  /** Linux: whether the desktop asks for a dark look (the web view may not say so itself). */
  desktopPrefersDark?(): Promise<boolean>;
  readonly core: CoreTransport;
  /** A URL the web view can load for a file on disk (a thumbnail or preview). */
  fileUrl(path: string): string;
  /** Lets the web view read files under this folder (the open library, the preview folder). */
  allowDirectory(path: string): Promise<void>;
  /** Asks for a library folder (`*.trailback`). Null when cancelled. */
  pickLibrary(): Promise<string | null>;
  /** Asks for a photo folder to add (사진 폴더 추가…). Null when cancelled. */
  /** A folder chosen in the system dialog; `title` names what it is for (default 사진 폴더 추가). */
  pickFolder(title?: string): Promise<string | null>;
  /** Asks where to make a new library. Null when cancelled. */
  pickNewLibrary(): Promise<string | null>;
  /** Asks where to save a file, e.g. a book's PDF. Null when cancelled. */
  pickSaveFile(defaultName: string, filter: { name: string; extensions: string[] }): Promise<string | null>;
  /** The panel the core describes (files.panel): a save panel or an open panel for its file types. Null when cancelled. */
  pickFile(panel: FilePanel): Promise<string | null>;
  /** Opens a file in its default app (저장한 PDF 열기). */
  openFile(path: string): Promise<void>;
  /** Opens a link in the system (the Microsoft Store page for the HEVC extension). */
  openUrl(url: string): Promise<void>;
  /** Shows a file in the system's file manager (Finder에서 보기 → 탐색기에서 보기). */
  reveal(path: string): Promise<void>;
  /** The folder of the core's local log on this PC (파일 > 로그 폴더 열기); null where there is none. */
  logDir(): Promise<string | null>;
  /** One line of timing (names and milliseconds only) for the app's timing log, so a slow start can be read without asking anyone to count seconds. */
  logTiming(line: string): void;
  /** Closes the window, which ends the app (파일 > 종료). */
  /** `reason` goes to the app's local log, so a quit nobody expected can be traced. */
  quit(reason?: string): Promise<void>;
  /** The window's close button (and Alt+F4): `handler` decides whether the app quits, by calling `quit` when it should. */
  onCloseRequested(handler: () => void): Promise<() => void>;
  /** A second start of the app handed this running one a library folder (the Mac's onOpenURL). */
  onOpenLibrary(listener: (path: string) => void): Promise<() => void>;
  /** Files dragged in from the file manager: their paths and where they were let go (CSS pixels). Returns the unlisten. */
  onFileDrop(listener: (paths: string[], x: number, y: number) => void): Promise<() => void>;
  /** The window's title bar text (Mac: the library's title, ContentView's navigationTitle). */
  setWindowTitle(title: string): Promise<void>;
  /** Writes bytes to a file in the app's temporary folder and gives its path (a map picture for a book). */
  writeTempFile(name: string, bytes: Uint8Array): Promise<string>;
  /** A library named when the app was started (on its command line), opened instead of the last one. */
  startupLibrary(): Promise<string | null>;
  /** What the library's files look like now (null when there is no library): the kept first screen is shown only while it is the same. */
  libraryStamp(path: string): Promise<string | null>;
}
