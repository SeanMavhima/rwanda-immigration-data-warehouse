"use client";
import { useState } from "react";
import { Card, DataTable, input, Loading, PageHeader, useApi } from "@/components/ui";

type Term = { term: string; definition: string; steward: string | null; related_metric: string | null; status: string };
type Metric = { metric_code: string; label: string; description: string; unit: string; dimensions: string[]; is_additive: boolean; certified: boolean; owner_role: string };

export default function Glossary() {
  const [q, setQ] = useState("");
  const t = useApi<Term[]>("/catalog/glossary");
  const m = useApi<Metric[]>("/analytics/metrics");
  const f = (s: string) => !q || s.toLowerCase().includes(q.toLowerCase());
  return (
    <>
      <PageHeader title="Business glossary & metric definitions"
        description="Agreed business terms and the governed metric definitions behind every dashboard figure. Definitions are drafts pending DGIE validation."
        actions={<input className={input} placeholder="Search" value={q} onChange={(e) => setQ(e.target.value)} />} />
      <Loading error={t.error} loading={t.loading && !t.data} />
      <div className="grid gap-4">
        <Card title="Terms">
          <DataTable rows={(t.data ?? []).filter((x) => f(x.term + x.definition))} columns={[
            { key: "term", label: "Term", render: (x) => <b>{x.term}</b> },
            { key: "definition", label: "Definition" },
            { key: "related_metric", label: "Metric", render: (x) => <span className="font-mono text-xs">{x.related_metric ?? ""}</span> },
            { key: "steward", label: "Steward" },
            { key: "status", label: "Status" },
          ]} />
        </Card>
        <Card title="Semantic-layer metrics" subtitle="semantic.metric: one definition used by the API, dashboards and exports">
          <DataTable rows={(m.data ?? []).filter((x) => f(x.metric_code + x.label + x.description))} columns={[
            { key: "metric_code", label: "Code", render: (x) => <span className="font-mono text-xs">{x.metric_code}</span> },
            { key: "label", label: "Label" },
            { key: "description", label: "Definition", render: (x) => <span className="text-xs">{x.description}</span> },
            { key: "unit", label: "Unit" },
            { key: "dimensions", label: "Dimensions", render: (x) => <span className="text-xs">{x.dimensions.join(", ")}</span> },
            { key: "is_additive", label: "Additive", render: (x) => (x.is_additive ? "yes" : "no") },
            { key: "certified", label: "Certified", render: (x) => (x.certified ? "yes" : "draft") },
          ]} />
        </Card>
      </div>
    </>
  );
}
