import type { ReactNode } from "react";
import { inline, STYLE } from "./markdown";

/** THIRD_PARTY_NOTICES.md read for display: headings, tables, bullet lists and paragraphs. Links are shown as text. */
function Inline({ text }: { text: string }) {
  return <>{inline(text).map((run, i) => {
    const style = run.style ?? 0;
    let node: ReactNode = run.text;
    if (style & STYLE.code) node = <code>{node}</code>;
    if (style & STYLE.strong) node = <strong>{node}</strong>;
    if (style & STYLE.emphasized) node = <em>{node}</em>;
    return <span key={i}>{node}</span>;
  })}</>;
}

const cells = (line: string) => line.trim().replace(/^\|/, "").replace(/\|$/, "").split("|").map((c) => c.trim());

export function NoticesView({ source }: { source: string }) {
  const lines = source.replace(/\r\n/g, "\n").split("\n");
  const out: ReactNode[] = [];
  let paragraph: string[] = [];
  const flush = () => { if (paragraph.length) { out.push(<p key={out.length}><Inline text={paragraph.join(" ")} /></p>); paragraph = []; } };
  for (let i = 0; i < lines.length; i++) {
    const line = lines[i];
    if (/^\s*\|/.test(line)) {
      flush();
      const rows: string[][] = [];
      while (i < lines.length && /^\s*\|/.test(lines[i])) { if (!/^\s*\|[\s:|-]+\|\s*$/.test(lines[i])) rows.push(cells(lines[i])); i++; }
      i--;
      const [head, ...body] = rows;
      out.push(
        <table key={out.length} className="notices-table">
          <thead><tr>{head.map((c, k) => <th key={k}><Inline text={c} /></th>)}</tr></thead>
          <tbody>{body.map((r, k) => <tr key={k}>{r.map((c, j) => <td key={j}><Inline text={c} /></td>)}</tr>)}</tbody>
        </table>);
    } else if (/^#{1,3}\s/.test(line)) {
      flush();
      const level = line.match(/^#+/)![0].length;
      const H = (level === 1 ? "h2" : level === 2 ? "h3" : "h4") as "h2";
      out.push(<H key={out.length} className={`md-h${level}`}><Inline text={line.replace(/^#+\s*/, "")} /></H>);
    } else if (/^\s*[-*]\s/.test(line)) {
      flush();
      out.push(<div key={out.length} className="md-li"><span className="md-marker">•</span><span><Inline text={line.replace(/^\s*[-*]\s+/, "")} /></span></div>);
    } else if (line.trim() === "") flush();
    else paragraph.push(line.trim());
  }
  flush();
  return <div className="notices-text">{out}</div>;
}
