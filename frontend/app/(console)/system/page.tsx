"use client";
import { BarChart } from "@/components/charts";
import { btnGhost, Card, DataTable, Kpi, Loading, PageHeader, Status, useApi } from "@/components/ui";
import { fmt } from "@/lib/api";

type H = {
  database: { database: string; version: string; size: string; connections: number; cache_hit_pct: number | null; max_connections: string };
  schemas: { schema: string; relations: number; size: string; size_bytes: number }[];
  fact_partitions: number;
  activity: { state: string | null; n: number }[];
  recent_runs: { run_id: number; mode: string; status: string; started_at: string; finished_at: string | null }[];
};

export default function SystemHealth() {
  const h = useApi<H>("/system/health");
  const d = h.data;
  return (
    <>
      <PageHeader title="System health" description="Database size, connections, cache efficiency and storage by layer. Application metrics are also exposed at /metrics in Prometheus format."
        actions={<button className={btnGhost} onClick={h.reload}>Refresh</button>} />
      <Loading error={h.error} loading={h.loading && !d} />
      {d && (
        <>
          <div className="mb-4 grid grid-cols-2 gap-3 lg:grid-cols-4">
            <Kpi label="Database size" value={d.database.size} sub={d.database.database} />
            <Kpi label="Connections" value={`${d.database.connections} / ${d.database.max_connections}`} />
            <Kpi label="Buffer cache hit ratio" value={fmt.pct(d.database.cache_hit_pct)} />
            <Kpi label="Border fact partitions" value={String(d.fact_partitions)} sub="monthly range partitions" />
          </div>
          <div className="grid gap-4 xl:grid-cols-2">
            <Card title="Storage by schema">
              <BarChart data={d.schemas.map((s) => ({ label: s.schema, value: Number(s.size_bytes), detail: `${s.relations} relations` }))}
                format={(v) => fmt.bytes(v)} valueLabel="Bytes" />
            </Card>
            <Card title="Recent pipeline runs">
              <DataTable rows={d.recent_runs} columns={[
                { key: "run_id", label: "Run" }, { key: "mode", label: "Mode" },
                { key: "status", label: "Status", render: (r) => <Status value={r.status} /> },
                { key: "started_at", label: "Started", render: (r) => fmt.dateTime(r.started_at) },
                { key: "finished_at", label: "Finished", render: (r) => fmt.dateTime(r.finished_at) },
              ]} />
              <p className="mt-3 text-xs text-gray-500">Server: {d.database.version}</p>
              <p className="mt-1 text-xs text-gray-500">Sessions: {d.activity.map((a) => `${a.state ?? "background"} ${a.n}`).join(" · ")}</p>
            </Card>
          </div>
        </>
      )}
    </>
  );
}
