"use client";
// Lightweight SQL editor: a transparent textarea over a highlighted <pre>, kept in scroll sync.
import { useRef } from "react";

const KW = new Set(("select from where group by order having limit offset join left right full inner outer cross on as and or not in is null " +
  "between like ilike case when then else end with distinct union all except intersect asc desc nulls first last over partition " +
  "filter within lateral exists true false interval date timestamp explain analyze any values cast").split(" "));
const FN = new Set("count sum avg min max round coalesce nullif date_trunc extract percentile_cont row_number rank dense_rank lag lead to_char now greatest least string_agg array_agg".split(" "));

function esc(s: string) { return s.replace(/&/g, "&amp;").replace(/</g, "&lt;").replace(/>/g, "&gt;"); }

export function highlight(sql: string): string {
  const re = /(--[^\n]*)|('(?:[^']|'')*')|(\b\d+(?:\.\d+)?\b)|([A-Za-z_][A-Za-z0-9_]*)|([\s\S])/g;
  let out = "", m: RegExpExecArray | null;
  while ((m = re.exec(sql))) {
    if (m[1]) out += `<span class="sql-com">${esc(m[1])}</span>`;
    else if (m[2]) out += `<span class="sql-str">${esc(m[2])}</span>`;
    else if (m[3]) out += `<span class="sql-num">${m[3]}</span>`;
    else if (m[4]) {
      const w = m[4].toLowerCase();
      out += KW.has(w) ? `<span class="sql-kw">${esc(m[4])}</span>` : FN.has(w) ? `<span class="sql-fn">${esc(m[4])}</span>` : esc(m[4]);
    } else out += esc(m[5]);
  }
  return out + "\n";
}

export function SqlEditor({ value, onChange, onRun, height = 220 }: { value: string; onChange: (v: string) => void; onRun?: () => void; height?: number }) {
  const pre = useRef<HTMLPreElement>(null);
  return (
    <div className="sql-wrap overflow-hidden rounded-md border border-gray-300 bg-white" style={{ height }}>
      <pre ref={pre} aria-hidden className="h-full overflow-hidden" dangerouslySetInnerHTML={{ __html: highlight(value) }} />
      <textarea aria-label="SQL query" spellCheck={false} value={value}
        onChange={(e) => onChange(e.target.value)}
        onScroll={(e) => { if (pre.current) { pre.current.scrollTop = e.currentTarget.scrollTop; pre.current.scrollLeft = e.currentTarget.scrollLeft; } }}
        onKeyDown={(e) => {
          if ((e.ctrlKey || e.metaKey) && e.key === "Enter") { e.preventDefault(); onRun?.(); }
          if (e.key === "Tab") {
            e.preventDefault();
            const t = e.currentTarget, s = t.selectionStart;
            onChange(value.slice(0, s) + "  " + value.slice(t.selectionEnd));
            requestAnimationFrame(() => { t.selectionStart = t.selectionEnd = s + 2; });
          }
        }} />
    </div>
  );
}
