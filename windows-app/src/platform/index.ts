import type { Platform } from "./types";
import { tauriPlatform } from "./tauri";
import { devBridgePlatform } from "./devBridge";

export type { Platform, CoreTransport } from "./types";

export const platform: Platform = "__TAURI_INTERNALS__" in window ? tauriPlatform() : devBridgePlatform();
