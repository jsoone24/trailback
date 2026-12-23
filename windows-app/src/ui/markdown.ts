/**
 * How a memo's Markdown is read for display: JournalMarkdown.blocks, line by line, so line breaks stay.
 * The core can send the blocks itself (note.blocks); this reading is used until it does.
 */
export type InlineRun = { text: string; style?: number; link?: string };
export type Block =
  | { type: "paragraph"; text: string; runs?: InlineRun[] }
  | { type: "heading"; level: number; text: string; runs?: InlineRun[] }
  | { type: "listItem"; marker: string; depth: number; text: string; runs?: InlineRun[] }
  | { type: "quote"; text: string; runs?: InlineRun[] }
  | { type: "code"; text: string }
  | { type: "rule" }
  | { type: "image"; id: string; label: string };

/** InlineMarkdown.Style bits. */
export const STYLE = { emphasized: 1, strong: 2, code: 4, strikethrough: 8 } as const;

export function blocks(source: string): Block[] {
  const result: Block[] = [];
  let paragraph: string[] = [], quote: string[] = [], code: string[] | null = null;
  const flush = () => {
    if (paragraph.length) { result.push({ type: "paragraph", text: paragraph.join("\n") }); paragraph = []; }
    if (quote.length) { result.push({ type: "quote", text: quote.join("\n") }); quote = []; }
  };
  for (const line of source.replace(/\r\n/g, "\n").split("\n")) {
    const trimmed = line.trim();
    if (code) {
      if (trimmed.startsWith("```")) { result.push({ type: "code", text: code.join("\n") }); code = null; } else code.push(line);
      continue;
    }
    if (trimmed.startsWith("```")) { flush(); code = []; continue; }
    if (!trimmed) { flush(); continue; }
    const picture = trimmed.match(/^!\[((?:\\.|[^\]\\])*)\]\(journey-attachment:([^)\s]+)\)$/);
    if (picture) { flush(); result.push({ type: "image", id: picture[2], label: picture[1].replace(/\\(.)/g, "$1") }); continue; }
    const hashes = trimmed.match(/^#*/)![0].length;
    if (hashes >= 1 && hashes <= 6 && (trimmed.length === hashes || trimmed[hashes] === " ")) {
      flush();
      let text = trimmed.slice(hashes).trim();
      const closing = text.match(/#*$/)![0].length;
      if (closing > 0 && (closing === text.length || text[text.length - closing - 1] === " ")) text = text.slice(0, text.length - closing).trim();
      result.push({ type: "heading", level: hashes, text });
      continue;
    }
    const compact = trimmed.replace(/ /g, "");
    if (compact.length >= 3 && "-*_".includes(compact[0]) && [...compact].every((c) => c === compact[0])) { flush(); result.push({ type: "rule" }); continue; }
    if (trimmed.startsWith(">")) {
      if (paragraph.length) { result.push({ type: "paragraph", text: paragraph.join("\n") }); paragraph = []; }
      const body = trimmed.slice(1);
      quote.push(body.startsWith(" ") ? body.slice(1) : body);
      continue;
    }
    const item = listItem(line);
    if (item) { flush(); result.push(item); continue; }
    if (quote.length) flush();
    paragraph.push(line);
  }
  if (code) result.push({ type: "code", text: code.join("\n") });
  flush();
  return result;
}

function listItem(line: string): Block | null {
  let depth = 0, rest = line;
  while (rest[0] === " " || rest[0] === "\t") { depth += rest[0] === "\t" ? 2 : 1; rest = rest.slice(1); }
  let marker: string;
  if ("-*+".includes(rest[0] ?? "x") && rest[1] === " ") { marker = "•"; rest = rest.slice(2); }
  else {
    const digits = rest.match(/^[0-9]{1,9}/)?.[0];
    if (!digits) return null;
    const after = rest.slice(digits.length);
    if (!(after[0] === "." || after[0] === ")") || after[1] !== " ") return null;
    marker = `${digits}.`; rest = after.slice(2);
  }
  if (marker === "•" && /^\[( |x|X)\]( |$)/.test(rest)) { marker = rest.startsWith("[ ]") ? "☐" : "☑"; rest = rest.slice(3); }
  return { type: "listItem", marker, depth: Math.floor(depth / 2), text: rest.trim() };
}

/** Bold, italic, code, strikethrough and links, keeping spaces and line breaks (a plain reading of InlineMarkdown). */
export function inline(text: string): InlineRun[] {
  const runs: InlineRun[] = [];
  const pattern = /(`[^`]+`)|(\*\*[^*]+\*\*|__[^_]+__)|(~~[^~]+~~)|(\*[^*\s][^*]*\*|_[^_\s][^_]*_)|(\[[^\]]*\]\([^)\s]+\))|(https?:\/\/[^\s<]+)/g;
  let last = 0;
  for (const m of text.matchAll(pattern)) {
    if (m.index! > last) runs.push({ text: text.slice(last, m.index) });
    const [all] = m;
    if (m[1]) runs.push({ text: all.slice(1, -1), style: STYLE.code });
    else if (m[2]) runs.push({ text: all.slice(2, -2), style: STYLE.strong });
    else if (m[3]) runs.push({ text: all.slice(2, -2), style: STYLE.strikethrough });
    else if (m[4]) runs.push({ text: all.slice(1, -1), style: STYLE.emphasized });
    else if (m[5]) { const [, label, href] = all.match(/^\[([^\]]*)\]\(([^)]+)\)$/)!; runs.push({ text: label || href, link: href }); }
    else runs.push({ text: all, link: all });
    last = m.index! + all.length;
  }
  if (last < text.length) runs.push({ text: text.slice(last) });
  return runs;
}
