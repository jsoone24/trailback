import { useEffect, useMemo, useState } from "react";
import { getCurrentWindow } from "@tauri-apps/api/window";
import { isEnglish } from "../i18n";
import { platform } from "../platform";
import { useDark } from "./useDark";
import { Core } from "../core/api";
import { Settings } from "./Settings";

/** The page of the settings window (index.html?settings=1): the same Settings, on the main window's trailbackd. */
export function SettingsWindow() {
  const core = useMemo(() => new Core(platform.core, true), []);
  const [state, setState] = useState<"starting" | "ready" | string>("starting");
  const dark = useDark();
  const close = () => { void getCurrentWindow().close(); };
  // The window is made with the Korean title; the Mac names it for the language in use.
  useEffect(() => { if (isEnglish) void getCurrentWindow().setTitle("Settings").catch(() => {}); }, []);
  useEffect(() => {
    core.connect()
      .then(() => setState("ready")).catch((e) => setState((e as Error).message));
    return core.client.onExit(() => close());
  }, [core]);
  useEffect(() => {
    const key = (e: KeyboardEvent) => { if (e.key === "Escape" || (e.ctrlKey && e.key.toLowerCase() === "w")) { e.preventDefault(); close(); } };
    window.addEventListener("keydown", key);
    return () => window.removeEventListener("keydown", key);
  }, []);
  return (
    <div className={`app settings-page ${dark ? "dark" : "light"}`}>
      {state === "ready" ? <Settings core={core} onClose={close} windowed /> : <p className="supporting pre">{state === "starting" ? "" : state}</p>}
    </div>
  );
}
