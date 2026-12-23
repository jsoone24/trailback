// Vite plugin for working on the screen in a plain browser: runs trailbackd (or the mock core) next to
// the dev server and passes its lines over Vite's WebSocket. The Tauri app does not use this.
//
//   TRAILBACKD=/path/to/trailbackd TRAILBACKD_ARGS="--resources ../Sources/Journey/Resources" npm run dev
//
// Without TRAILBACKD it runs dev/mock-trailbackd.mjs.
import { spawn, type ChildProcessWithoutNullStreams } from "node:child_process";
import { createInterface } from "node:readline";
import { createReadStream, mkdirSync, readFileSync, statSync, writeFileSync } from "node:fs";
import { tmpdir } from "node:os";
import path from "node:path";
import type { Plugin } from "vite";

export function coreBridge(): Plugin {
  let child: ChildProcessWithoutNullStreams | null = null;
  const allowed = new Set<string>();
  let stderrTail = "";

  return {
    name: "trailback-core-bridge",
    apply: "serve",
    configureServer(server) {
      const ws = server.ws;
      const start = () => {
        if (child) { ws.send("trailbackd:ready", {}); return; }
        const program = process.env.TRAILBACKD ?? process.execPath;
        const args = process.env.TRAILBACKD
          ? (process.env.TRAILBACKD_ARGS ?? "").split(" ").filter(Boolean)
          : [path.resolve(__dirname, "mock-trailbackd.mjs")];
        const started = spawn(program, args, { stdio: ["pipe", "pipe", "pipe"] });
        child = started;
        stderrTail = "";
        createInterface({ input: started.stdout, crlfDelay: Infinity }).on("line", (line) => ws.send("trailbackd:line", line));
        started.stderr.on("data", (chunk) => {
          process.stderr.write(chunk);
          stderrTail = (stderrTail + chunk.toString()).slice(-2000);
        });
        started.on("exit", (code) => {
          if (child === started) child = null;
          ws.send("trailbackd:exit", { code, detail: stderrTail });
        });
        started.on("error", (error) => {
          if (child === started) child = null;
          ws.send("trailbackd:exit", { code: null, detail: String(error) });
        });
        ws.send("trailbackd:ready", {});
      };
      ws.on("trailbackd:start", start);
      ws.on("trailbackd:send", (line: string) => child?.stdin.write(line + "\n"));
      ws.on("trailbackd:stop", () => { child?.kill(); child = null; });
      ws.on("trailbackd:allow", (dir: string) => allowed.add(path.resolve(dir)));
      ws.on("trailbackd:stampOf", (dir: string) => {
        let stamp: string | null = null;
        try {
          try { const t = readFileSync(path.join(dir, "FirstScreen.token"), "utf8").trim(); if (t && t.length < 100) { ws.send("trailbackd:stamp", { path: dir, stamp: `tok:${t}` }); return; } } catch { /* no mark */ }
          const parts: string[] = [];
          for (const name of ["Archive.sqlite", "Archive.sqlite-wal", "Library.json"]) {
            try { const s = statSync(path.join(dir, name)); parts.push(`${name}:${s.size}:${s.mtimeMs}`); } catch { if (name === "Archive.sqlite") throw new Error("none"); }
          }
          stamp = parts.join("|");
        } catch { /* no library */ }
        ws.send("trailbackd:stamp", { path: dir, stamp });
      });
      // A map picture for a book, written where trailbackd can read it.
      ws.on("trailbackd:writeTemp", ({ name, base64 }: { name: string; base64: string }) => {
        try {
          const dir = path.join(tmpdir(), "trailback-snapshots");
          mkdirSync(dir, { recursive: true });
          const file = path.join(dir, path.basename(name));
          writeFileSync(file, Buffer.from(base64, "base64"));
          ws.send("trailbackd:wroteTemp", { name, path: file });
        } catch (error) { ws.send("trailbackd:wroteTemp", { name, error: String(error) }); }
      });

      // For the checks that start the app again: the core is stopped, so the next page starts a core of its own.
      server.middlewares.use("/@trailback-core-stop", (_req, res) => { child?.kill(); child = null; res.end("stopped"); });

      // Thumbnails and previews, only from folders the screen opened.
      server.middlewares.use("/@trailback-file", (req, res) => {
        const url = new URL(req.url ?? "", "http://localhost");
        const file = path.resolve(url.searchParams.get("path") ?? "");
        const inside = [...allowed].some((dir) => file === dir || file.startsWith(dir + path.sep));
        try {
          if (!inside || !statSync(file).isFile()) throw new Error("not allowed");
        } catch {
          res.statusCode = 404; res.end(); return;
        }
        res.setHeader("Content-Type", file.toLowerCase().endsWith(".png") ? "image/png" : "image/jpeg");
        createReadStream(file).pipe(res);
      });
      server.httpServer?.on("close", () => child?.kill());
    },
  };
}
