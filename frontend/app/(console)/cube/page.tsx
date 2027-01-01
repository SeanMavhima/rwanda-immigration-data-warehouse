"use client";
import { useState } from "react";
import { BarChart, LineChart, Series } from "@/components/charts";
import { Card, DataTable, input, Loading, PageHeader, useApi } from "@/components/ui";
import { fmt } from "@/lib/api";

type Measure = { code: string; label: string; unit: string };
type Node = Record<string, number | string | null> & { node_code: string; node_name: string; network_code: string; region_code: string };
type Cube = {
  level: string; parent: string | null; measure: string; label: string; unit: string; date_from: string; date_to: string;
  next_level: string | null; scope: string[]; rows: Node[]; trend: { month_start: string; node_code: string; value: number | null }[];
};
type Crumb = { level: string; parent: string | null; label: string };

const SERVICES = ["*", "VISA", "PASSPORT", "RES_PERMIT", "WORK_PERMIT", "CITIZENSHIP", "ETD", "NID_DIASPORA", "LAISSEZ_PASSER",
  "FOREIGNER_ID", "BORDER_PASS"];
const LEVEL_LABEL: Record<string, string> = { NATIONAL: "National", NETWORK: "Network", REGION: "Region / province", OFFICE: "Service point" };
const COLUMNS: { key: string; label: string; f: (v: unknown) => string }[] = [
  { key: "received", label: "Applications", f: fmt.int },
  { key: "approval_rate", label: "Approval %", f: fmt.pct },
  { key: "avg_processing_days", label: "Avg days", f: (v) => fmt.num(v, 1) },
  { key: "tickets", label: "Visits", f: fmt.int },
  { key: "avg_wait_minutes", label: "Wait (min)", f: (v) => fmt.num(v, 1) },
  { key: "consular_requests", label: "Consular", f: fmt.int },
  { key: "passports_dispatched", label: "Pouched", f: fmt.int },
  { key: "entries", label: "Entries", f: fmt.int },
  { key: "fees_usd", label: "Fees (USD)", f: fmt.usd },
];

function valueFormat(unit: string) {
  if (unit === "%") return (v: number) => `${v.toFixed(1)}%`;
  if (unit === "USD") return (v: number) => fmt.usd(v);
  if (unit === "days" || unit === "min") return (v: number) => v.toFixed(1);
  return (v: number) => Math.round(v).toLocaleString("en-GB");
}

export default function CubeExplorer() {
  const [path, setPath] = useState<Crumb[]>([{ level: "NETWORK", parent: null, label: "All networks" }]);
  const [measure, setMeasure] = useState("received");
  const [service, setService] = useState("*");
  const [from, setFrom] = useState("");
  const [to, setTo] = useState("");
  const here = path[path.length - 1];
  const q = new URLSearchParams({ level: here.level, measure, service, ...(here.parent ? { parent: here.parent } : {}),
    ...(from ? { date_from: from } : {}), ...(to ? { date_to: to } : {}) });
  const cube = useApi<Cube>(`/network/cube?${q}`);
  const measures = useApi<Measure[]>("/network/measures");
  const nat = useApi<Cube>(`/network/cube?level=NATIONAL&measure=${measure}&service=${service}`);
  const c = cube.data;
  const f = valueFormat(c?.unit ?? "count");

  const drill = (code: string) => {
    if (!c?.next_level) return;
    const n = c.rows.find((r) => r.node_code === code);
    setPath([...path, { level: c.next_level, parent: code, label: n?.node_name ?? code }]);
  };
  const top = (c?.rows ?? []).slice(0, 6).map((r) => r.node_code);
  const series: Series[] = top.map((code) => ({
    name: c?.rows.find((r) => r.node_code === code)?.node_name ?? code,
    points: (c?.trend ?? []).filter((t) => t.node_code === code).map((t) => ({ x: t.month_start, y: t.value == null ? null : Number(t.value) })),
  }));
  const national = nat.data?.rows?.[0];

  return (
    <>
      <PageHeader title="Cube explorer"
        description="OLAP drill-down over the network cube (mart_network.mv_network_cube): one GROUPING SETS aggregate across applications, office visits, consular services, diplomatic-bag dispatch and border movements, conformed on organisation, service and month. Ratios are recomputed from additive sums at every level."
        actions={
          <div className="flex flex-wrap items-end gap-2 text-xs">
            <label>Measure<br />
              <select className={input} value={measure} onChange={(e) => setMeasure(e.target.value)}>
                {(measures.data ?? []).map((m) => <option key={m.code} value={m.code}>{m.label}</option>)}
              </select></label>
            <label>Service<br />
              <select className={input} value={service} onChange={(e) => setService(e.target.value)}>
                {SERVICES.map((s) => <option key={s} value={s}>{s === "*" ? "All services" : s}</option>)}
              </select></label>
            <label>From<br /><input type="month" className={input} value={from.slice(0, 7)}
              onChange={(e) => setFrom(e.target.value ? `${e.target.value}-01` : "")} /></label>
            <label>To<br /><input type="month" className={input} value={to.slice(0, 7)}
              onChange={(e) => setTo(e.target.value ? `${e.target.value}-01` : "")} /></label>
          </div>
        } />
      <nav aria-label="Drill path" className="mb-3 flex flex-wrap items-center gap-1 text-sm">
        <span className="text-gray-500">Rwanda{national ? ` (${f(Number(national[measure] ?? 0))})` : ""}</span>
        {path.map((p, i) => (
          <span key={i} className="flex items-center gap-1">
            <span className="text-gray-400">›</span>
            {i < path.length - 1
              ? <button className="text-blue-700 hover:underline" onClick={() => setPath(path.slice(0, i + 1))}>{p.label}</button>
              : <span className="font-medium text-gray-900">{p.label} <span className="font-normal text-gray-500">({LEVEL_LABEL[p.level]})</span></span>}
          </span>
        ))}
      </nav>
      <Loading error={cube.error} loading={cube.loading && !c} />
      {c && (
        <div className="grid gap-4 xl:grid-cols-2">
          <Card title={`${c.label} by ${LEVEL_LABEL[c.level].toLowerCase()}`}
            subtitle={`${fmt.month(c.date_from)} to ${fmt.month(c.date_to)}${c.next_level ? ` · click a bar to drill to ${LEVEL_LABEL[c.next_level].toLowerCase()}` : ""}`}>
            <BarChart data={c.rows.map((r) => ({ key: r.node_code, label: r.node_name, value: r[measure] == null ? 0 : Number(r[measure]) }))}
              valueLabel={c.label} format={f} maxBars={30} onSelect={c.next_level ? drill : undefined} />
            {!c.rows.length && <p className="py-6 text-center text-sm text-gray-500">No rows at this level in your scope ({c.scope.join(", ")}).</p>}
          </Card>
          <Card title={`${c.label}: monthly trend`} subtitle="Top six nodes at this level">
            <LineChart series={series} xFormat={fmt.month} yLabel={c.unit} />
          </Card>
          <Card className="xl:col-span-2" title="All measures at this level" subtitle="Drill-across: application, visit, consular, dispatch and border facts side by side">
            <DataTable rows={c.rows} onRowClick={c.next_level ? (r) => drill(r.node_code) : undefined} columns={[
              { key: "node_name", label: LEVEL_LABEL[c.level] },
              ...COLUMNS.map((k) => ({ key: k.key, label: k.label, align: "right" as const, render: (r: Node) => k.f(r[k.key]) })),
            ]} />
          </Card>
        </div>
      )}
    </>
  );
}
