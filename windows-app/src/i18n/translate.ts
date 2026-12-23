/** The English translation of one piece of text, from the Mac's table and the app's own extra table. No DOM: the screens
 *  (index.ts) and the string check (dev/check-strings.mjs) use the same function. */
type Pattern = { regex: RegExp; template: string; order: number[] };
const escape = (s: string) => s.replace(/[.*+?^${}()|[\]\\]/g, "\\$&");

export function compile(table: Record<string, string>) {
  const exact = new Map<string, string>();
  const patterns: Pattern[] = [];
  for (const [key, value] of Object.entries(table)) {
    if (!/%(\d+\$)?(@|lld|d|ld|lu|f)/.test(key)) { exact.set(key, value); continue; }
    // A pattern with hardly any fixed text of its own ("%@가", "%@장") would take apart ordinary lines.
    if (key.replace(/%(?:\d+\$)?(?:@|lld|d|ld|lu|f)/g, "").replace(/[\s\p{P}\p{S}]/gu, "").length < 3) continue;
    const order: number[] = [];
    let next = 0;
    const source = key.split(/(%(?:\d+\$)?(?:@|lld|d|ld|lu|f)|%%)/).map((part) => {
      if (part === "%%") return "%";
      const m = part.match(/^%(?:(\d+)\$)?(?:@|lld|d|ld|lu|f)$/);
      if (!m) return escape(part);
      order.push(m[1] ? Number(m[1]) - 1 : next++);
      return "((?:(?! · ).)+?)";
    }).join("");
    patterns.push({ regex: new RegExp(`^${source}$`, "s"), template: value, order });
  }
  // The longest fixed text first: the most specific line wins.
  patterns.sort((a, b) => b.regex.source.length - a.regex.source.length);
  return { exact, patterns };
}


export function makeTranslator(table: Record<string, string>): (text: string) => string {
  const { exact, patterns } = compile(table);
  const translate = (text: string): string => {
    const lead = text.match(/^\s*/)![0], trail = text.match(/\s*$/)![0];
    let core = text.trim();
    if (!core) return text;
    // A separator left at an end of a piece ("· 추정"): translated apart from the text.
    const edge = core.match(/^([·,\s]*)(.*?)([·,\s]*)$/s)!;
    if (edge[1] || edge[3]) {
      if (!edge[2]) return text;
      const inner = translate(edge[2]);
      return inner === edge[2] ? text : lead + edge[1] + inner + edge[3] + trail;
    }
    const hit = exact.get(core);
    if (hit !== undefined) return lead + hit + trail;
    // A checked menu item ("✓ 사진 정보", "✓ 기차"): the words after the mark on their own.
    const mark = core.match(/^(✓ )(.+)$/s);
    if (mark) { const inner = translate(mark[2]); if (inner !== mark[2]) return lead + mark[1] + inner + trail; }
    // A line made of pieces ("5 days · 31장"): each piece on its own.
    for (const glue of [" · ", ", "]) {
      if (!core.includes(glue)) continue;
      const whole = core.split(glue).map(translate).join(glue);
      if (whole !== core) return lead + whole + trail;
    }
    const opens = core.match(/^(.*?)\s*(열기|접기|펼치기)$/);
    if (opens && opens[1]) {
      const verb = { "열기": "Open", "접기": "Collapse", "펼치기": "Expand" }[opens[2]];
      const what = translate(opens[1]);
      if (what !== opens[1]) return lead + `${verb} ${what}` + trail;
    }
    const date = core.match(/^(\d{4})년 (\d{1,2})월 (\d{1,2})일(?: ([월화수목금토일])요일)?$/);
    if (date) {
      const d = new Date(Date.UTC(Number(date[1]), Number(date[2]) - 1, Number(date[3])));
      const long = d.toLocaleDateString("en-US", { weekday: date[4] ? "long" : undefined, month: "short", day: "numeric", year: "numeric", timeZone: "UTC" });
      return lead + long + trail;
    }
    const monthDay = core.match(/^(\d{1,2})월 (\d{1,2})일 (\d{1,2}:\d{2})$/);
    if (monthDay) return lead + `${["Jan", "Feb", "Mar", "Apr", "May", "Jun", "Jul", "Aug", "Sep", "Oct", "Nov", "Dec"][Number(monthDay[1]) - 1]} ${monthDay[2]} ${monthDay[3]}` + trail;
    const near = core.match(/^(.+) 주변$/);
    if (near && !exact.has(core)) return lead + `Near ${near[1]}` + trail;
    const ways = core.match(/^길 ([\d,]+)개$/);
    if (ways) return lead + `${ways[1]} ways` + trail;
    const files = core.match(/^파일 ([\d,]+)개$/);
    if (files) return lead + (files[1] === "1" ? "1 file" : `${files[1]} files`) + trail;
    for (const p of patterns) {
      const m = core.match(p.regex);
      if (!m) continue;
      const args = m.slice(1).map((a) => exact.get(a.trim()) ?? (a === core ? a : translate(a)));
      let used = 0;
      const out = p.template.replace(/%%|%(?:(\d+)\$)?(?:@|lld|d|ld|lu|f)/g, (token, pos) => {
        if (token === "%%") return "%";
        const index = pos ? Number(pos) - 1 : used++;
        const arg = args[p.order.indexOf(index)] ?? args[index];
        return arg ?? "";
      });
      return lead + out + trail;
    }
    // Counts the Mac writes with AppLanguage.photos / days.
    const count = core.match(/^(?:사진 )?([\d,]+)장$/);
    if (count) return lead + (count[1] === "1" ? "1 photo" : `${count[1]} photos`) + trail;
    const dayN = core.match(/^(\d+)일차$/);
    if (dayN) return lead + `Day ${dayN[1]}` + trail;
    const points = core.match(/^점 ([\d,]+)개$/);
    if (points) return lead + (points[1] === "1" ? "1 point" : `${points[1]} points`) + trail;
    const candidates = core.match(/^(.+) 후보$/);
    if (candidates) { const what = translate(candidates[1]); if (what !== candidates[1]) return lead + `${what} candidates` + trail; }
    const hint = core.match(/^(.+) 단서$/);
    if (hint) { const what = translate(hint[1]); if (what !== hint[1]) return lead + `${what} hint` + trail; }
    const days = core.match(/^([\d,]+)일$/);
    if (days) return lead + (days[1] === "1" ? "1 day" : `${days[1]} days`) + trail;
    return text;
  };
  // The Mac's table says "%lld photos" for any count; one photo is singular here (and for "1 days", "1 points").
  const singular = (text: string) => text.replace(/(^|[^\d,.])1 (photos|days|points)\b/g, (_, lead, noun) => `${lead}1 ${noun.slice(0, -1)}`);
  // The same lines come back with every redraw (times, file names, labels): each text is worked out once.
  const seen = new Map<string, string>();
  return (text: string) => {
    const known = seen.get(text);
    if (known !== undefined) return known;
    const out = translate(text);
    const result = out === text ? out : singular(out);
    if (seen.size > 20000) seen.clear();
    seen.set(text, result);
    return result;
  };
}
