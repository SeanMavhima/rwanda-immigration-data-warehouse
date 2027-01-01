"use client";
import Link from "next/link";
import { can, useMe } from "@/components/shell";
import { Card, Classification, DataTable, Kpi, Loading, PageHeader, Status, useApi } from "@/components/ui";
import { fmt } from "@/lib/api";

type Layer = { layer: string; objects: number; rows: number | null; classifications: string[] };
type Run = { run_id: number; mode: string; status: string; started_at: string; seconds: number };
type Fact = { fact_table: string; fact_type: string; business_process: string; grain: string; load_strategy: string; owner_role: string };
type Bus = { facts: Fact[]; dimensions: string[]; cells: { fact_table: string; dimension: string; roles: string }[] };
const FACT_TYPE: Record<string, string> = {
  TRANSACTION: "Transaction", ACCUMULATING_SNAPSHOT: "Accumulating snapshot", PERIODIC_SNAPSHOT: "Periodic snapshot",
  FACTLESS: "Factless (coverage)", BRIDGE: "Bridge", AGGREGATE: "Aggregate",
};

function BusMatrix({ bus }: { bus: Bus }) {
  const has = new Map(bus.cells.map((c) => [`${c.fact_table}|${c.dimension}`, c.roles]));
  const facts = bus.facts.filter((f) => bus.cells.some((c) => c.fact_table === f.fact_table));
  return (
    <div className="overflow-x-auto">
      <table className="text-xs">
        <thead>
          <tr>
            <th className="sticky left-0 bg-white px-2 py-1 text-left font-medium text-gray-600">Business process (fact)</th>
            {bus.dimensions.map((d) => (
              <th key={d} className="h-28 w-7 align-bottom font-normal text-gray-600">
                <div className="w-7 origin-bottom-left translate-x-4 -rotate-60 whitespace-nowrap">{d.replace(/^dim_/, "")}</div>
              </th>
            ))}
          </tr>
        </thead>
        <tbody>
          {facts.map((f) => (
            <tr key={f.fact_table} className="border-t border-gray-100">
              <td className="sticky left-0 bg-white px-2 py-1">
                <div className="font-medium text-gray-900">{f.business_process}</div>
                <div className="text-[11px] text-gray-500">{f.fact_table} · {FACT_TYPE[f.fact_type] ?? f.fact_type}</div>
              </td>
              {bus.dimensions.map((d) => {
                const roles = has.get(`${f.fact_table}|${d}`);
                return (
                  <td key={d} className="text-center" title={roles ? `${d}: ${roles}` : undefined}>
                    {roles ? <span className="inline-block h-3 w-3 rounded-sm bg-blue-600" aria-label={`uses ${d}`} /> : ""}
                  </td>
                );
              })}
            </tr>
          ))}
        </tbody>
      </table>
      <p className="mt-2 text-xs text-gray-500">Derived from the warehouse&apos;s foreign keys (gov.v_bus_matrix), so it cannot drift from the schema.
        A shared column means the facts are conformed on that dimension and can be drilled across.</p>
    </div>
  );
}
const FLOW = ["staging", "bronze", "silver", "ref", "gold", "mart", "semantic"];

function LayerBox({ l }: { l: Layer }) {
  return (
    <Link href={`/catalog?layer=${l.layer}`} className="block w-40 rounded-md border border-gray-200 p-3 hover:border-blue-500">
      <div className="text-sm font-semibold">{l.layer}</div>
      <div className="text-xs text-gray-600 tabular">{l.objects} objects · {fmt.compact(l.rows)} rows</div>
      <div className="mt-1 flex flex-wrap gap-1">{(l.classifications ?? []).filter(Boolean).map((c) => <Classification key={c} value={c} />)}</div>
    </Link>
  );
}

export default function Warehouse() {
  const me = useMe();
  const layers = useApi<Layer[]>("/catalog/schemas");
  const runs = useApi<Run[]>(can(me, "pipelines:view") ? "/pipelines/runs?limit=5" : null);
  const dq = useApi<{ overall_score: number | null; rules: { passed: boolean | null }[] }>(can(me, "dq:view") ? "/dq/summary" : null);
  const bus = useApi<Bus>("/network/bus-matrix");
  const all = layers.data ?? [];
  const flow = FLOW.map((f) => all.find((l) => l.layer === f)).filter((l): l is Layer => !!l);
  const support = all.filter((l) => !FLOW.includes(l.layer));
  const sorted = [...flow, ...support];
  const last = runs.data?.[0];
  return (
    <>
      <PageHeader title="Warehouse overview"
        description="Medallion layers from raw landing (Bronze) through conformed 3NF (Silver) to the dimensional model (Gold), data marts and the semantic layer." />
      <div className="mb-4 grid grid-cols-2 gap-3 lg:grid-cols-4">
        <Kpi label="Catalogued objects" value={fmt.int(sorted.reduce((s, l) => s + Number(l.objects), 0))} />
        <Kpi label="Estimated rows" value={fmt.compact(sorted.reduce((s, l) => s + Number(l.rows ?? 0), 0))} />
        <Kpi label="Data quality score" value={fmt.pct(dq.data?.overall_score)} sub={dq.data ? `${dq.data.rules.filter((r) => r.passed).length}/${dq.data.rules.length} rules passing` : ""} />
        <Kpi label="Last pipeline run" value={last ? `#${last.run_id}` : "-"} sub={last ? `${last.mode} · ${last.status} · ${last.seconds}s` : ""} />
      </div>
      <Card title="Architecture layers" subtitle="Data flows left to right; each layer is a separate schema with its own grants">
        <Loading error={layers.error} loading={layers.loading && !layers.data} />
        <div className="flex flex-wrap items-center gap-2">
          {flow.map((l, i) => (
            <div key={l.layer} className="flex items-center gap-2">
              <LayerBox l={l} />
              {i < flow.length - 1 && <span aria-hidden className="text-gray-400">→</span>}
            </div>
          ))}
        </div>
        {support.length > 0 && (
          <>
            <div className="mb-2 mt-4 text-xs font-medium text-gray-500">Supporting schemas (operations metadata, audit, governance)</div>
            <div className="flex flex-wrap gap-2">{support.map((l) => <LayerBox key={l.layer} l={l} />)}</div>
          </>
        )}
      </Card>
      <Card title="Enterprise bus matrix" subtitle="Kimball fact types and the conformed dimensions each business process uses" className="mt-4">
        <Loading error={bus.error} loading={bus.loading && !bus.data} />
        {bus.data && <BusMatrix bus={bus.data} />}
      </Card>
      {runs.data && (
        <Card title="Recent pipeline runs" className="mt-4">
          <DataTable rows={runs.data} columns={[
            { key: "run_id", label: "Run" }, { key: "mode", label: "Mode" },
            { key: "status", label: "Status", render: (r) => <Status value={r.status} /> },
            { key: "started_at", label: "Started", render: (r) => fmt.dateTime(r.started_at) },
            { key: "seconds", label: "Seconds", align: "right" },
          ]} />
        </Card>
      )}
    </>
  );
}
