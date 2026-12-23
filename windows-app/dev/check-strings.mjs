// Every Korean string the app's code can show, checked against the English table: no screen, browser or core needed.
//
//   node dev/check-strings.mjs            lists each Korean literal (text, title, aria-label, template, menu title, message)
//                                         that the English translator leaves in Korean, outside dev/check-strings.allow
//   Second pass, the other direction: English sentences written into the code (two or more words, no Korean) that a person
//   would read in the Korean UI. Korean is the key, so a bare English literal on screen is a leftover. Known fine ones
//   (CSS values, shortcuts, proper names, log text) are in dev/check-strings-english.allow.
//
// The same translate function the screens use (src/i18n/translate.ts) is run on each literal. A template with
// ${...} is tried whole with a sample number in each hole, and, failing that, piece by piece. Exit 1 when something is left.
import fs from "node:fs";
import path from "node:path";
import { fileURLToPath, pathToFileURL } from "node:url";
import { createRequire } from "node:module";

const here = path.dirname(fileURLToPath(import.meta.url));
const root = path.resolve(here, "..");
const ts = createRequire(import.meta.url)("typescript");
const { makeTranslator } = await import(pathToFileURL(path.join(root, "src/i18n/translate.ts")).href);
const table = { ...JSON.parse(fs.readFileSync(path.join(root, "src/i18n/en.json"), "utf8")), ...JSON.parse(fs.readFileSync(path.join(root, "src/i18n/extra-en.json"), "utf8")) };
const translate = makeTranslator(table);
const hangul = /[가-힣]/;
const allowFile = path.join(here, "check-strings.allow");
const allow = fs.existsSync(allowFile) ? fs.readFileSync(allowFile, "utf8").split("\n").filter((l) => l.trim() && !l.startsWith("#")).map((l) => new RegExp(l)) : [];

const files = [];
(function walk(d) { for (const f of fs.readdirSync(d, { withFileTypes: true })) { const p = path.join(d, f.name); if (f.isDirectory()) walk(p); else if (/\.tsx?$/.test(f.name)) files.push(p); } })(path.join(root, "src"));

const engAllowFile = path.join(here, "check-strings-english.allow");
const engAllow = fs.existsSync(engAllowFile) ? fs.readFileSync(engAllowFile, "utf8").split("\n").filter((l) => l.trim() && !l.startsWith("#")).map((l) => new RegExp(l)) : [];
const english = new Map();
// two words of 2+ letters, starting with a capital or containing a lowercase word; nothing like a path, selector, identifier or code
const looksEnglish = (t) => !hangul.test(t) && /^[A-Z][a-z]+(?:[ '’,.\-][A-Za-z']+){1,}[.!?…]?$/.test(t.trim()) && t.trim().split(/\s+/).length >= 2;
const left = new Map();
const pass = (text) => { const t = text.replace(/\s+/g, " ").trim(); return !hangul.test(t) || !hangul.test(translate(t)) || allow.some((r) => r.test(t)); };
for (const file of files) {
  if (file.includes(`${path.sep}i18n${path.sep}`) || file.endsWith("devBridge.ts")) continue;
  const src = fs.readFileSync(file, "utf8");
  const sf = ts.createSourceFile(file, src, ts.ScriptTarget.Latest, true, file.endsWith("x") ? ts.ScriptKind.TSX : ts.ScriptKind.TS);
  const note = (node, text) => { if (pass(text)) return; const { line } = sf.getLineAndCharacterOfPosition(node.getStart()); const key = text.replace(/\s+/g, " ").trim(); if (!left.has(key)) left.set(key, `${path.relative(root, file)}:${line + 1}`); };
  const visit = (node) => {
    if (ts.isImportDeclaration(node) || ts.isExportDeclaration(node) || ts.isLiteralTypeNode(node) || ts.isTypeAliasDeclaration(node) || ts.isInterfaceDeclaration(node)) return;
    if (ts.isTemplateExpression(node)) {
      // whole, with a sample in each hole; or each piece alone
      const whole = node.head.text + node.templateSpans.map((s, i) => (i % 2 ? "3" : "12") + s.literal.text).join("");
      const pieces = [node.head.text, ...node.templateSpans.map((s) => s.literal.text)];
      if (hangul.test(whole) && !pass(whole) && !pieces.filter((p) => hangul.test(p)).every(pass)) note(node, whole);
      node.templateSpans.forEach((s) => visit(s.expression));
      return;
    }
    // JSX text beside {expressions} is one line on screen ("{n}장"): checked as that line, a sample in each hole.
    if (ts.isJsxElement(node) || ts.isJsxFragment(node)) {
      const kids = node.children;
      if (kids.some((k) => ts.isJsxExpression(k)) && kids.every((k) => ts.isJsxText(k) || ts.isJsxExpression(k))) {
        const line = kids.map((k) => (ts.isJsxText(k) ? k.text : "12")).join("");
        if (hangul.test(line) && (pass(line) || kids.filter((k) => ts.isJsxText(k) && hangul.test(k.text)).every((k) => pass(k.text) || pass(line)))) { kids.forEach((k) => { if (ts.isJsxExpression(k) && k.expression) visit(k.expression); }); ts.isJsxElement(node) && visit(node.openingElement); return; }
      }
    }
    // "text" + value + "text": one line too.
    if (ts.isBinaryExpression(node) && node.operatorToken.kind === ts.SyntaxKind.PlusToken) {
      const parts = []; const flat = (n) => { if (ts.isBinaryExpression(n) && n.operatorToken.kind === ts.SyntaxKind.PlusToken) { flat(n.left); flat(n.right); } else parts.push(n); }; flat(node);
      if (parts.some((n) => ts.isStringLiteral(n) && hangul.test(n.text))) {
        const line = parts.map((n) => (ts.isStringLiteral(n) || ts.isNoSubstitutionTemplateLiteral(n) ? n.text : "12")).join("");
        if (pass(line)) { parts.forEach((n) => { if (!ts.isStringLiteral(n)) visit(n); }); return; }
      }
    }
    const noteEnglish = (n, text) => { const t = text.replace(/\s+/g, " ").trim(); if (!looksEnglish(t) || engAllow.some((r) => r.test(t))) return; if (!english.has(t)) { const { line } = sf.getLineAndCharacterOfPosition(n.getStart()); english.set(t, `${path.relative(root, file)}:${line + 1}`); } };
    if (ts.isStringLiteral(node) || ts.isNoSubstitutionTemplateLiteral(node)) { if (hangul.test(node.text)) note(node, node.text); else noteEnglish(node, node.text); }
    else if (ts.isJsxText(node)) { if (hangul.test(node.text)) note(node, node.text); else noteEnglish(node, node.text); }
    ts.forEachChild(node, visit);
  };
  visit(sf);
}
for (const [text, where] of left) console.log(`${where}  ${text.slice(0, 160)}`);
console.log(left.size ? `${left.size} Korean strings the English table does not cover` : "all Korean strings are covered");
for (const [text, where] of english) console.log(`${where}  [English] ${text.slice(0, 160)}`);
console.log(english.size ? `${english.size} English literals that would show in the Korean UI` : "no English leftovers in Korean mode");
process.exit(left.size || english.size ? 1 : 0);
