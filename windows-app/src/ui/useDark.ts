import { useEffect, useMemo, useState } from "react";
import { platform } from "../platform";

/**
 * Whether the screen is dark: the web view's own answer, or where it gives none (WebKitGTK does not follow a dark
 * GTK theme or the desktop's color-scheme everywhere) the desktop's: GTK_THEME, GNOME's color-scheme, KDE's scheme.
 */
export function useDark(): boolean {
  const query = useMemo(() => window.matchMedia("(prefers-color-scheme: dark)"), []);
  const [web, setWeb] = useState(query.matches);
  const [desktop, setDesktop] = useState(false);
  useEffect(() => {
    const change = () => setWeb(query.matches);
    query.addEventListener("change", change);
    return () => query.removeEventListener("change", change);
  }, [query]);
  useEffect(() => {
    // Only Linux has a desktop answer to ask for; elsewhere the web view's own is the only one.
    const ask = /Linux/.test(navigator.userAgent) && !/Android/.test(navigator.userAgent) ? platform.desktopPrefersDark : undefined;
    if (!ask) return;
    let live = true;
    const read = () => { void ask().then((on) => { if (live) setDesktop(on); }).catch(() => {}); };
    read();
    const timer = window.setInterval(read, 5000);
    return () => { live = false; window.clearInterval(timer); };
  }, []);
  return web || desktop;
}
