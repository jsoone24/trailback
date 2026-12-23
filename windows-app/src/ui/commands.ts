/** Sends a menu command to whichever screen handles it (TripView, MapView). */
export type CommandName = "fitMap" | "previousDay" | "nextDay" | "map:overview" | "map:day" | "map:both" | "journal:write" | "journal:newRun" | "findPlace" | "photo:time" | "photo:place" | "photo:remove" | "photo:move" | "showInspector" | "toggleInspector" | "analyze" | "stopAnalyze" | "book" | "editTrip" | "hop:draw" | "hop:revert" | `hop:mode:${string}` | `draw:mode:${string}`;
export function sendCommand(name: CommandName) {
  window.dispatchEvent(new CustomEvent("trailback:command", { detail: name }));
}
