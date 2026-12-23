// Reads the Mac app's English table (Korean text is the key) into src/i18n/en.json for the Windows screens.
// Run: node scripts/gen-i18n.mjs
import fs from "node:fs";
import path from "node:path";
import { fileURLToPath } from "node:url";

const here = path.dirname(fileURLToPath(import.meta.url));
const source = path.resolve(here, "../../Sources/Journey/Resources/Localization/en.lproj/Localizable.strings");
const out = path.resolve(here, "../src/i18n/en.json");
const text = fs.readFileSync(source, "utf8").replace(/\/\*[\s\S]*?\*\//g, "");
const unescape = (s) => s.replace(/\\(["\\nt])/g, (_, c) => (c === "n" ? "\n" : c === "t" ? "\t" : c));
const table = {};
const re = /"((?:\\.|[^"\\])*)"\s*=\s*"((?:\\.|[^"\\])*)"\s*;/g;
for (let m; (m = re.exec(text)); ) {
  const key = unescape(m[1]), value = unescape(m[2]);
  if (key && value && key !== value) table[key] = value;
}
fs.mkdirSync(path.dirname(out), { recursive: true });
fs.writeFileSync(out, JSON.stringify(table));
console.log(`${Object.keys(table).length} strings -> ${path.relative(process.cwd(), out)}`);
