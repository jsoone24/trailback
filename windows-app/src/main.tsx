import { createRoot } from "react-dom/client";
import { App } from "./ui/App";
import { SettingsWindow } from "./ui/SettingsWindow";
import { installTranslation } from "./i18n";
import "./ui/app.css";
import { setTimingSink } from "./core/rpc";
import { platform } from "./platform";
import { mark } from "./ui/timings";

installTranslation();
setTimingSink((line) => platform.logTiming(line));
mark("page started");
// The web view's own menu ("Open Image in New Window", "Save Image As"…) is in English and means nothing here. The app's
// menus call preventDefault themselves; this catches everywhere else, except where copy and paste are useful.
document.addEventListener("contextmenu", (e) => {
  if (e.defaultPrevented) return;
  const target = e.target as HTMLElement | null;
  if (target?.closest("input, textarea, [contenteditable='true'], .selectable")) return;
  e.preventDefault();
});
// A choice made in the settings window reaches the maps of the main window through the shared storage.
window.addEventListener("storage", (e) => {
  if (e.key?.startsWith("recall.") && e.key.endsWith(".photos")) window.dispatchEvent(new CustomEvent("trailback:photoDisplay"));
  else if (e.key?.startsWith("map.")) window.dispatchEvent(new Event("trailback:tiles"));
});
const isSettingsWindow = new URLSearchParams(location.search).get("settings") === "1";
createRoot(document.getElementById("root")!).render(isSettingsWindow ? <SettingsWindow /> : <App />);
