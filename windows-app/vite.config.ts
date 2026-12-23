import { defineConfig } from "vite";
import react from "@vitejs/plugin-react";
import { coreBridge } from "./dev/vite-core-bridge";

// Tauri loads the dev server at this fixed port (src-tauri/tauri.conf.json).
export default defineConfig({
  plugins: [react(), coreBridge()],
  clearScreen: false,
  server: { port: 1420, strictPort: true, host: process.env.TAURI_DEV_HOST || false, fs: { allow: [".."] } },
  envPrefix: ["VITE_", "TAURI_ENV_"],
  // E2E_PROD_REACT=1 (timing runs): React's production build and no JSX dev calls, in the dev server that carries the core bridge.
  ...(process.env.E2E_PROD_REACT ? { oxc: { jsx: { runtime: "automatic", development: false } } } : {}),
  optimizeDeps: { exclude: ["maplibre-gl"], ...(process.env.E2E_PROD_REACT ? { rolldownOptions: { transform: { define: { "process.env.NODE_ENV": '"production"' } } } } : {}) },
  build: { target: "es2022", sourcemap: !!process.env.TAURI_ENV_DEBUG, chunkSizeWarningLimit: 2000 },
});
