/**
 * Language (AppLanguage): English when the system's first language is English, Korean otherwise, as on the Mac.
 * Korean text is the key of every string, so the screens are written in Korean and, for an English reader, the
 * Mac's own English table (en.json, made by scripts/gen-i18n.mjs) is applied to what the screen shows.
 */
export const isEnglish = (navigator.languages?.[0] ?? navigator.language ?? "ko").toLowerCase().startsWith("en");
/** The locale for dates and names. */
export const locale = isEnglish ? "en-US" : "ko-KR";

import { makeTranslator } from "./translate";

export function installTranslation() {
  document.documentElement.lang = isEnglish ? "en" : "ko";
  if (!isEnglish) return;
  void Promise.all([import("./en.json"), import("./extra-en.json")]).then(([macTable, extra]) => {
    const translate = makeTranslator({ ...(macTable.default as Record<string, string>), ...(extra.default as Record<string, string>) });

    const originals = new WeakMap<Node, string>(); // what the screen last wrote into a text node
    const written = new WeakMap<Node, string>(); // what this translator last wrote
    const skip = new Set(["SCRIPT", "STYLE", "TEXTAREA", "INPUT", "CODE", "PRE"]);
    const attributes = ["title", "aria-label", "aria-valuetext", "placeholder", "alt"];

    const translateElement = (el: Element) => {
      for (const name of attributes) {
        const v = el.getAttribute(name);
        if (v) { const t = translate(v); if (t !== v) el.setAttribute(name, t); }
      }
      if (skip.has(el.tagName) || el.closest(".selectable, .markdown, .journal-field")) return;
      const texts = Array.from(el.childNodes).filter((n): n is Text => n.nodeType === Node.TEXT_NODE);
      if (texts.length === 0 || texts.length !== el.childNodes.length) {
        // Text beside elements: each piece alone.
        // A lone character is only taken when it is a word of its own on the Mac (배 = Ferry beside a check box).
        for (const node of texts) if ((node.nodeValue ?? "").trim().length > 1 || (node.nodeValue ?? "").trim() === "배") one(node);
        return;
      }
      const parts = texts.map((n) => (written.get(n) === n.nodeValue ? originals.get(n) ?? n.nodeValue ?? "" : n.nodeValue ?? ""));
      texts.forEach((n, i) => { if (written.get(n) !== n.nodeValue) originals.set(n, parts[i]); });
      const joined = parts.join("");
      const result = translate(joined);
      if (result === joined && texts.length > 1) { texts.forEach((n, i) => { const t = translate(parts[i]); const v = t; if (n.nodeValue !== v) n.nodeValue = v; if (v !== parts[i]) written.set(n, v); }); return; }
      if (result === joined) { texts.forEach((n, i) => { if (n.nodeValue !== parts[i]) { n.nodeValue = parts[i]; written.set(n, parts[i]); } }); return; }
      texts.forEach((n, i) => { const v = i === 0 ? result : ""; if (n.nodeValue !== v) n.nodeValue = v; written.set(n, v); });
    };
    const one = (node: Text) => {
      const value = node.nodeValue ?? "";
      if (written.get(node) === value) return;
      originals.set(node, value);
      const t = translate(value);
      if (t !== value) { node.nodeValue = t; written.set(node, t); }
    };
    const walk = (root: Node) => {
      if (root.nodeType === Node.TEXT_NODE) { if (root.parentElement) translateElement(root.parentElement); return; }
      if (root.nodeType !== Node.ELEMENT_NODE) return;
      translateElement(root as Element);
      root.childNodes.forEach((c) => { if (c.nodeType === Node.ELEMENT_NODE) walk(c); });
    };

    walk(document.body);
    document.title = translate(document.title);
    let queue = new Set<Node>(), scheduled = false;
    const flush = () => { scheduled = false; const nodes = queue; queue = new Set(); nodes.forEach((n) => { if (n.isConnected) walk(n); }); };
    new MutationObserver((records) => {
      for (const r of records) {
        if (r.type === "childList") r.addedNodes.forEach((n) => queue.add(n.nodeType === Node.TEXT_NODE ? n.parentElement ?? n : n));
        else if (r.type === "characterData") { if (r.target.parentElement) queue.add(r.target.parentElement); }
        else if (r.target) queue.add(r.target);
        if (r.type === "childList" && r.target.nodeType === Node.ELEMENT_NODE) queue.add(r.target);
      }
      if (!scheduled) { scheduled = true; queueMicrotask(flush); }
    }).observe(document.body, { subtree: true, childList: true, characterData: true, attributes: true, attributeFilter: attributes });
  });
}

