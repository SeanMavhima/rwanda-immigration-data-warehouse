"use client";
import { useEffect, useState } from "react";
import { Card, Classification, DataTable, input, Loading, PageHeader, useApi } from "@/components/ui";
import { fmt } from "@/lib/api";

type Ds = { dataset_name: string; layer: string; object_type: string; description: string | null; classification: string; retention_code: string | null; row_estimate: number | null };
type Detail = Ds & { business_owner: string | null; data_steward: string | null; last_synced_at: string;
  columns: { column_name: string; ordinal: number; data_type: string; is_nullable: boolean; description: string | null; classification: string | null }[];
  upstream: { from_dataset: string; transform_job: string }[]; downstream: { to_dataset: string; transform_job: string }[] };

export default function Catalog() {
  const [layer, setLayer] = useState("");
  const [q, setQ] = useState("");
  const [sel, setSel] = useState<string | null>(null);
  useEffect(() => { setLayer(new URLSearchParams(window.location.search).get("layer") ?? ""); }, []);
  const ds = useApi<Ds[]>(`/catalog/datasets${layer ? `?layer=${layer}` : ""}`);
  const d = useApi<Detail>(sel ? `/catalog/datasets/${encodeURIComponent(sel)}` : null);
  const layers = useApi<{ layer: string }[]>("/catalog/schemas");
  const rows = (ds.data ?? []).filter((x) => !q || x.dataset_name.includes(q.toLowerCase()) || (x.description ?? "").toLowerCase().includes(q.toLowerCase()));
  return (
    <>
      <PageHeader title="Schema & table explorer" description="Catalogue of every warehouse object, its classification, retention, columns and immediate lineage. Kept in sync with the database by gov.sync_catalogue()."
        actions={
          <div className="flex gap-2">
            <select className={input} value={layer} onChange={(e) => setLayer(e.target.value)}>
              <option value="">All layers</option>
              {(layers.data ?? []).map((l) => <option key={l.layer}>{l.layer}</option>)}
            </select>
            <input className={input} placeholder="Search" value={q} onChange={(e) => setQ(e.target.value)} />
          </div>
        } />
      <Loading error={ds.error} loading={ds.loading && !ds.data} />
      <div className="grid gap-4 xl:grid-cols-[1fr_1.2fr]">
        <Card title={`${rows.length} objects`}>
          <DataTable rows={rows} maxHeight={640} onRowClick={(r) => setSel(r.dataset_name)} columns={[
            { key: "dataset_name", label: "Object", render: (r) => <span className="font-mono text-xs">{r.dataset_name}</span> },
            { key: "object_type", label: "Type" },
            { key: "classification", label: "Class", render: (r) => <Classification value={r.classification} /> },
            { key: "row_estimate", label: "Rows", align: "right", render: (r) => fmt.compact(r.row_estimate) },
          ]} />
        </Card>
        {d.data ? (
          <Card title={d.data.dataset_name} subtitle={d.data.description ?? undefined}>
            <dl className="mb-3 grid grid-cols-2 gap-x-6 gap-y-1 text-xs">
              <dt className="text-gray-500">Classification</dt><dd><Classification value={d.data.classification} /></dd>
              <dt className="text-gray-500">Retention</dt><dd>{d.data.retention_code ?? "-"}</dd>
              <dt className="text-gray-500">Business owner</dt><dd>{d.data.business_owner ?? "-"}</dd>
              <dt className="text-gray-500">Data steward</dt><dd>{d.data.data_steward ?? "-"}</dd>
              <dt className="text-gray-500">Upstream</dt><dd className="font-mono">{d.data.upstream.map((u) => u.from_dataset).join(", ") || "-"}</dd>
              <dt className="text-gray-500">Downstream</dt><dd className="font-mono">{d.data.downstream.map((u) => u.to_dataset).join(", ") || "-"}</dd>
            </dl>
            <DataTable rows={d.data.columns} maxHeight={460} columns={[
              { key: "column_name", label: "Column", render: (c) => <span className="font-mono text-xs">{c.column_name}</span> },
              { key: "data_type", label: "Type", render: (c) => <span className="text-xs">{c.data_type}</span> },
              { key: "is_nullable", label: "Null", render: (c) => (c.is_nullable ? "yes" : "no") },
              { key: "classification", label: "Class", render: (c) => (c.classification ? <Classification value={c.classification} /> : "") },
              { key: "description", label: "Description", render: (c) => <span className="text-xs text-gray-600">{c.description ?? ""}</span> },
            ]} />
          </Card>
        ) : <Card><p className="text-sm text-gray-500">Select an object to see its columns and lineage.</p></Card>}
      </div>
    </>
  );
}
