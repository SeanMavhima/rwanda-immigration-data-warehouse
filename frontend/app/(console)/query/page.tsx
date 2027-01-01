"use client";
import { useState } from "react";
import { can, useMe } from "@/components/shell";
import { SqlEditor } from "@/components/sql-editor";
import { btn, btnGhost, Card, DataTable, PageHeader, Status, useApi } from "@/components/ui";
import { api, fmt } from "@/lib/api";

type Obj = { schema: string; name: string; kind: string; columns: { name: string; type: string }[] };
type Result = { mode: string; duration_ms: number; columns?: string[]; rows?: Record<string, unknown>[]; row_count?: number;
  truncated?: boolean; max_rows?: number; plan?: { Plan: PlanNode; "Planning Time"?: number; "Execution Time"?: number }[] };
type PlanNode = Record<string, unknown> & { "Node Type": string; Plans?: PlanNode[] };
type Hist = { query_id: number; sql_text: string; mode: string; status: string; duration_ms: number | null; row_count: number | null; message: string | null; executed_at: string };

const EXAMPLES: Record<string, string> = {
  "Monthly visa approval rate": `-- Approval rate by month for visas (Gold star schema)
SELECT d.month_start,
       sum(f.application_count)                               AS received,
       count(*) FILTER (WHERE f.is_decided)                   AS decided,
       round(100.0 * count(*) FILTER (WHERE f.is_approved)
             / nullif(count(*) FILTER (WHERE f.is_decided), 0), 1) AS approval_rate
FROM gold.fact_application f
JOIN gold.dim_date d    ON d.date_key = f.submitted_date_key
JOIN gold.dim_service s ON s.service_sk = f.service_sk
WHERE s.service_code = 'VISA'
GROUP BY d.month_start
ORDER BY d.month_start`,
  "Busiest border posts (partition pruning)": `SELECT p.post_name, m.direction, sum(f.movement_count) AS movements
FROM gold.fact_border_movement f
JOIN gold.dim_border_post p      ON p.border_post_sk = f.border_post_sk
JOIN gold.dim_movement_profile m ON m.movement_profile_sk = f.movement_profile_sk
WHERE f.movement_date >= DATE '2026-01-01' AND f.movement_date < DATE '2026-07-01'
GROUP BY 1, 2
ORDER BY movements DESC`,
  "Processing time vs target (mart)": `SELECT month_start, service_name, decided, p50_days, p90_days, pct_within_target
FROM mart_ops.processing_time_monthly
ORDER BY month_start DESC, service_name
LIMIT 50`,
};

function PlanTree({ node, depth = 0, totalMs }: { node: PlanNode; depth?: number; totalMs?: number }) {
  const time = node["Actual Total Time"] as number | undefined;
  const share = totalMs && time ? Math.min(100, (100 * time) / totalMs) : null;
  const rel = (node["Relation Name"] as string) ?? (node["Index Name"] as string) ?? "";
  const est = node["Plan Rows"] as number, act = node["Actual Rows"] as number | undefined;
  const misestimate = act !== undefined && est > 0 && (act / est > 10 || est / Math.max(act, 1) > 10);
  return (
    <div style={{ marginLeft: depth ? 16 : 0 }} className={depth ? "border-l border-gray-200 pl-3" : ""}>
      <div className="my-1 rounded border border-gray-200 bg-white p-2 text-xs">
        <div className="flex flex-wrap items-center gap-2">
          <span className="font-semibold text-gray-900">{node["Node Type"]}</span>
          {rel && <span className="font-mono text-blue-800">{rel}</span>}
          {node["Join Type"] ? <span className="text-gray-600">{String(node["Join Type"])} join</span> : null}
          {node["Parallel Aware"] ? <span className="rounded bg-gray-100 px-1">parallel</span> : null}
          {misestimate && <Status value="warn" />}
        </div>
        <div className="mt-0.5 flex flex-wrap gap-x-4 text-gray-600 tabular">
          <span>cost {String(node["Startup Cost"])}..{String(node["Total Cost"])}</span>
          <span>est. rows {fmt.int(est)}</span>
          {act !== undefined && <span>actual rows {fmt.int(act)} × {String(node["Actual Loops"])} loops</span>}
          {time !== undefined && <span>time {time.toFixed(2)} ms</span>}
          {node["Shared Hit Blocks"] !== undefined && <span>buffers hit {String(node["Shared Hit Blocks"])} read {String(node["Shared Read Blocks"])}</span>}
        </div>
        {["Index Cond", "Filter", "Hash Cond", "Recheck Cond", "Join Filter"].map((k) => node[k] ? (
          <div key={k} className="mt-0.5 font-mono text-[11px] text-gray-700">{k}: {String(node[k])}</div>) : null)}
        {node["Rows Removed by Filter"] ? <div className="text-[11px] text-gray-500">rows removed by filter: {fmt.int(node["Rows Removed by Filter"])}</div> : null}
        {node["Subplans Removed"] ? <div className="text-[11px] text-gray-500">partitions pruned: {String(node["Subplans Removed"])}</div> : null}
        {share !== null && (
          <div className="mt-1 h-1 rounded bg-gray-100"><div className="h-1 rounded" style={{ width: `${share}%`, background: "var(--series-1)" }} /></div>
        )}
      </div>
      {node.Plans?.map((p, i) => <PlanTree key={i} node={p} depth={depth + 1} totalMs={totalMs} />)}
    </div>
  );
}

function toCsv(cols: string[], rows: Record<string, unknown>[]) {
  const q = (v: unknown) => { const s = v === null || v === undefined ? "" : String(v); return /[",\n]/.test(s) ? `"${s.replace(/"/g, '""')}"` : s; };
  return [cols.join(","), ...rows.map((r) => cols.map((c) => q(r[c])).join(","))].join("\n");
}

export default function QueryExplorer() {
  const me = useMe();
  const [sql, setSql] = useState(EXAMPLES["Monthly visa approval rate"]);
  const [res, setRes] = useState<Result | null>(null);
  const [err, setErr] = useState<string | null>(null);
  const [busy, setBusy] = useState(false);
  const [filter, setFilter] = useState("");
  const schema = useApi<Obj[]>("/query/schema");
  const hist = useApi<Hist[]>("/query/history");

  async function run(mode: "execute" | "explain" | "analyze") {
    setBusy(true); setErr(null);
    try {
      setRes(await api<Result>("/query/execute", { method: "POST", body: JSON.stringify({ sql, mode }) }));
    } catch (e) { setErr((e as Error).message); setRes(null); }
    finally { setBusy(false); hist.reload(); }
  }

  function exportCsv() {
    if (!res?.columns || !res.rows) return;
    const url = URL.createObjectURL(new Blob([toCsv(res.columns, res.rows)], { type: "text/csv" }));
    const a = document.createElement("a"); a.href = url; a.download = "query_result.csv"; a.click(); URL.revokeObjectURL(url);
  }

  const objs = (schema.data ?? []).filter((o) => !filter || `${o.schema}.${o.name}`.includes(filter.toLowerCase()) || o.columns.some((c) => c.name.includes(filter.toLowerCase())));
  const plan = res?.plan?.[0];

  return (
    <>
      <PageHeader title="Query explorer"
        description="Read-only SQL against Gold, marts and the semantic layer. Statements are lexically checked, run as a restricted role with row- and column-level security and a timeout, capped in rows, and audited. Personal keys are not visible." />
      <div className="grid gap-4 xl:grid-cols-[280px_1fr]">
        <Card title="Schema browser" subtitle="Only objects and columns you may read">
          <input className="mb-2 w-full rounded border border-gray-300 px-2 py-1 text-sm" placeholder="Filter tables or columns" value={filter} onChange={(e) => setFilter(e.target.value)} />
          <div className="max-h-[560px] overflow-auto text-xs">
            {objs.map((o) => (
              <details key={`${o.schema}.${o.name}`} className="border-b border-gray-100 py-1">
                <summary className="cursor-pointer">
                  <span className="font-mono">{o.schema}.<b>{o.name}</b></span> <span className="text-gray-400">{o.kind === "table" ? "" : o.kind}</span>
                </summary>
                <ul className="ml-3 mt-1">
                  {o.columns.map((c) => (
                    <li key={c.name} className="flex cursor-pointer justify-between hover:text-blue-700" onClick={() => setSql((s) => s + (s.endsWith(" ") || s.endsWith("\n") ? "" : " ") + c.name)}>
                      <span className="font-mono">{c.name}</span><span className="text-gray-400">{c.type}</span>
                    </li>
                  ))}
                </ul>
              </details>
            ))}
          </div>
        </Card>
        <div className="space-y-4">
          <Card title="SQL" actions={
            <select className="rounded border border-gray-300 px-2 py-1 text-xs" value="" onChange={(e) => e.target.value && setSql(EXAMPLES[e.target.value])}>
              <option value="">Examples...</option>
              {Object.keys(EXAMPLES).map((k) => <option key={k}>{k}</option>)}
            </select>
          }>
            <SqlEditor value={sql} onChange={setSql} onRun={() => run("execute")} />
            <div className="mt-2 flex flex-wrap items-center gap-2">
              <button className={btn} disabled={busy} onClick={() => run("execute")}>Run (Ctrl+Enter)</button>
              <button className={btnGhost} disabled={busy} onClick={() => run("explain")}>Explain</button>
              <button className={btnGhost} disabled={busy} onClick={() => run("analyze")}>Explain analyze</button>
              {res?.rows && can(me, "export:csv") && <button className={btnGhost} onClick={exportCsv}>Export CSV</button>}
              {res && <span className="ml-auto text-xs text-gray-600 tabular">{res.mode} · {res.duration_ms} ms{res.row_count !== undefined && ` · ${res.row_count} rows${res.truncated ? ` (truncated at ${res.max_rows})` : ""}`}</span>}
            </div>
            {err && <div className="mt-2 rounded border border-red-200 bg-red-50 p-2 text-sm text-red-900">{err}</div>}
          </Card>
          {res?.rows && res.columns && (
            <Card title="Result">
              <DataTable rows={res.rows} columns={res.columns.map((c) => ({ key: c, label: c, render: (r: Record<string, unknown>) => r[c] === null ? <span className="text-gray-400">null</span> : String(r[c]) }))} />
            </Card>
          )}
          {plan && (
            <Card title="Execution plan" subtitle={[plan["Planning Time"] !== undefined && `planning ${plan["Planning Time"]} ms`, plan["Execution Time"] !== undefined && `execution ${plan["Execution Time"]} ms`].filter(Boolean).join(" · ") || "estimated (not executed)"}>
              <p className="mb-2 text-xs text-gray-600">Read from the innermost node outward. A warning marks a node where actual rows differ from estimated rows by more than 10×, which usually means stale statistics.</p>
              <PlanTree node={plan.Plan} totalMs={plan["Execution Time"]} />
              <details className="mt-2 text-xs"><summary className="cursor-pointer text-gray-600">Raw JSON plan</summary>
                <pre className="mt-1 max-h-80 overflow-auto rounded bg-gray-50 p-2">{JSON.stringify(res?.plan, null, 2)}</pre></details>
            </Card>
          )}
          <Card title="My query history" subtitle="Last 50 (also recorded in the audit trail)">
            <DataTable rows={hist.data ?? []} maxHeight={260} onRowClick={(h) => setSql(h.sql_text)} columns={[
              { key: "executed_at", label: "When", render: (h) => fmt.dateTime(h.executed_at) },
              { key: "mode", label: "Mode" },
              { key: "status", label: "Status", render: (h) => <Status value={h.status} /> },
              { key: "duration_ms", label: "ms", align: "right" },
              { key: "sql_text", label: "SQL", render: (h) => <span className="font-mono text-xs">{h.sql_text.slice(0, 90)}</span> },
            ]} />
          </Card>
        </div>
      </div>
    </>
  );
}
