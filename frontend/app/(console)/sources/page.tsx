"use client";
import { Card, Classification, DataTable, Loading, PageHeader, Status, useApi } from "@/components/ui";
import { fmt } from "@/lib/api";

type Src = Record<string, unknown> & { source_id: string; source_name: string; system_owner: string; source_type: string;
  integration_method: string; refresh_frequency: string; sensitivity: string; dsa_title: string | null; dsa_status: string | null };
type Resp = { sources: Src[]; watermarks: { source_entity: string; watermark_value: string; updated_at: string }[];
  schema_drift: { source_entity: string; added_columns: string[]; missing_columns: string[]; detected_at: string; acknowledged: boolean }[] };

export default function Sources() {
  const r = useApi<Resp>("/catalog/sources");
  return (
    <>
      <PageHeader title="Data sources"
        description="Registered source systems, their data-sharing agreements and ingestion freshness. Every source here is a mock containing synthetic data; agreements are placeholders pending legal review." />
      <Loading error={r.error} loading={r.loading && !r.data} />
      <Card title="Source register">
        <DataTable rows={r.data?.sources ?? []} columns={[
          { key: "source_id", label: "ID" },
          { key: "source_name", label: "Source" },
          { key: "system_owner", label: "Owner (assumed)" },
          { key: "source_type", label: "Type" },
          { key: "integration_method", label: "Integration" },
          { key: "refresh_frequency", label: "Refresh" },
          { key: "sensitivity", label: "Sensitivity", render: (s) => <Classification value={s.sensitivity} /> },
          { key: "dsa_title", label: "Agreement", render: (s) => <span>{s.dsa_title ?? "-"} {s.dsa_status && <span className="text-xs text-gray-500">({s.dsa_status})</span>}</span> },
        ]} />
      </Card>
      <div className="mt-4 grid gap-4 xl:grid-cols-2">
        <Card title="Extraction watermarks" subtitle="High-water marks used for incremental extraction">
          <DataTable rows={r.data?.watermarks ?? []} columns={[
            { key: "source_entity", label: "Entity" },
            { key: "watermark_value", label: "Watermark", render: (w) => fmt.dateTime(w.watermark_value) },
            { key: "updated_at", label: "Updated", render: (w) => fmt.dateTime(w.updated_at) },
          ]} />
        </Card>
        <Card title="Schema drift events" subtitle="Columns added to or missing from a source contract">
          <DataTable rows={r.data?.schema_drift ?? []} empty="No drift detected" columns={[
            { key: "source_entity", label: "Entity" },
            { key: "added_columns", label: "Added", render: (d) => (d.added_columns ?? []).join(", ") || "-" },
            { key: "missing_columns", label: "Missing", render: (d) => (d.missing_columns ?? []).join(", ") || "-" },
            { key: "detected_at", label: "Detected", render: (d) => fmt.dateTime(d.detected_at) },
            { key: "acknowledged", label: "State", render: (d) => <Status value={d.acknowledged ? "ok" : "warn"} /> },
          ]} />
        </Card>
      </div>
    </>
  );
}
