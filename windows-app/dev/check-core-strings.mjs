// The core's user-facing Korean texts against the Mac app's English table, read from the Swift sources: no core run needed.
//
//   node dev/check-core-strings.mjs
//
// 1. Every Korean `String(localized: "…")` in JourneyCore and TrailbackService must have an English entry in
//    Sources/Journey/Resources/Localization/en.lproj/Localizable.strings (interpolations \(x) match %@ / %lld / %1$@ …).
// 2. Korean literals that are NOT wrapped in String(localized:) and are not in the table are listed as "unwrapped" for
//    a person to read (most are data words such as place-name keywords). Only (1) fails the run; use `| grep unwrapped`.
import fs from "node:fs";
import path from "node:path";
import { fileURLToPath } from "node:url";

const here = path.dirname(fileURLToPath(import.meta.url));
const repo = path.resolve(here, "../..");
const hangul = /[가-힣]/;
const strings = fs.readFileSync(path.join(repo, "Sources/Journey/Resources/Localization/en.lproj/Localizable.strings"), "utf8").replace(/\/\*[\s\S]*?\*\//g, "");
const unescape = (s) => s.replace(/\\(["\\nt])/g, (_, c) => (c === "n" ? "\n" : c === "t" ? "\t" : c));
const keys = [];
for (const m of strings.matchAll(/"((?:\\.|[^"\\])*)"\s*=\s*"((?:\\.|[^"\\])*)"\s*;/g)) if (m[2]) keys.push(unescape(m[1]));
const exact = new Set(keys);
const esc = (s) => s.replace(/[.*+?^${}()|[\]\\]/g, "\\$&");
const patterns = keys.filter((k) => /%(\d+\$)?(@|lld|d|ld|f|\.\d+f)/.test(k) && k.replace(/%(\d+\$)?(@|lld|d|ld|f|\.\d+f)/g, "").replace(/\s/g, "").length >= 3).map((k) => new RegExp("^" + esc(k).replace(/%(\d+\\?\$)?(@|lld|d|ld|f|\\\.\d+f)/g, "(?:.+?)").replace(/%\d+\\\$@/g, ".+?") + "$", "s"));
const allowFile = path.join(here, "check-core-strings.allow");
const allow = fs.existsSync(allowFile) ? fs.readFileSync(allowFile, "utf8").split("\n").filter((l) => l.trim() && !l.startsWith("#")).map((l) => new RegExp(l)) : [];

const files = [];
for (const dir of ["Sources/JourneyCore", "Sources/TrailbackService"]) (function walk(d) { for (const f of fs.readdirSync(d, { withFileTypes: true })) { const p = path.join(d, f.name); if (f.isDirectory()) walk(p); else if (f.name.endsWith(".swift")) files.push(p); } })(path.join(repo, dir));

const stripComments = (s) => s.replace(/\/\*[\s\S]*?\*\//g, (m) => m.replace(/[^\n]/g, " ")).replace(/\/\/.*$/gm, (m) => " ".repeat(m.length));
const missing = new Map(), unwrapped = new Map(); let covered = 0;
for (const file of files) {
  const src = stripComments(fs.readFileSync(file, "utf8"));
  const rel = path.relative(repo, file);
  // literal: "…" with escapes and \( … ) interpolations (one level of parentheses)
  const lit = /"((?:\\\((?:[^()]|\([^()]*\))*\)|\\.|[^"\\\n])*)"/g;
  for (let m; (m = lit.exec(src)); ) {
    const body = m[1]; if (!hangul.test(body)) continue;
    const before = src.slice(Math.max(0, m.index - 40), m.index);
    const line = src.slice(0, m.index).split("\n").length;
    const key = body.replace(/\\\((?:[^()]|\([^()]*\))*\)/g, "\u0001").replace(/\\(["\\nt])/g, (_, c) => (c === "n" ? "\n" : c === "t" ? "\t" : c));
    const wrapped = /localized:\s*$/.test(before);
    const fit = (k) => exact.has(k) || exact.has(k.replace(/\u0001/g, "%@")) || exact.has(k.replace(/\u0001/g, "%lld")) || patterns.some((r) => r.test(k.replace(/\u0001/g, "x")));
    if (wrapped) { if (fit(key)) covered++; else if (!allow.some((r) => r.test(key.replace(/\u0001/g, "…")))) missing.set(key, `${rel}:${line}`); }
    else if (!fit(key) && !allow.some((r) => r.test(key.replace(/\u0001/g, "…")))) unwrapped.set(key, `${rel}:${line}`);
  }
}
const show = (k) => k.replace(/\u0001/g, "…").replace(/\n/g, "⏎").slice(0, 110);
for (const [k, w] of missing) console.log(`${w}  [no English] ${show(k)}`);
for (const [k, w] of unwrapped) console.log(`${w}  [unwrapped] ${show(k)}`);
console.log(`${covered} localized texts have an English entry; ${missing.size} without; ${unwrapped.size} Korean literals not wrapped`);
// unwrapped ones are mostly data words (mode names, matcher keywords); they are listed for a person to read, not failed on
process.exit(missing.size ? 1 : 0);
