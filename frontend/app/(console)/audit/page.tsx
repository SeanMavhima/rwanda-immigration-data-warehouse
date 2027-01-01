"use client";
import { useState } from "react";
import { btnGhost, Card, DataTable, input, Loading, PageHeader, Status, useApi } from "@/components/ui";
import { fmt } from "@/lib/api";

type Ev = { event_id: number; occurred_at: string; actor: string; actor_role: string | null; action: string; object_ref: string | null;
  outcome: string; detail: Record<string, unknown> | null; client_addr: string | null; hash_prefix: string };
type Verify = { is_valid: boolean; events_checked: number; first_broken_event: number | null };

export default function Audit() {
  const [action, setAction] = useState("");
  const ev = useApi<Ev[]>(`/audit/events?limit=300${action ? `&action=${encodeURIComponent(action)}` : ""}`);
  const v = useApi<Verify>("/audit/verify");
  const actions = [...new Set((ev.data ?? []).map((e) => e.action))].sort();
  return (
    <>
      <PageHeader title="Audit trail"
        description="Append-only, hash-chained log of logins, queries, exports, pipeline runs and administrative changes. Updates and deletes are blocked by triggers, and chain verification detects any tampering."
        actions={
          <div className="flex gap-2">
            <select className={input} value={action} onChange={(e) => setAction(e.target.value)}>
              <option value="">All actions</option>{actions.map((a) => <option key={a}>{a}</option>)}
            </select>
            <button className={btnGhost} onClick={() => { ev.reload(); v.reload(); }}>Refresh</button>
          </div>
        } />
      <Card title="Chain integrity" className="mb-4">
        <Loading error={v.error} loading={v.loading && !v.data} />
        {v.data && (
          <div className="flex items-center gap-3 text-sm">
            <Status value={v.data.is_valid ? "ok" : "fail"} />
            <span>{v.data.is_valid ? `Hash chain intact across ${fmt.int(v.data.events_checked)} events.` : `Chain broken at event ${v.data.first_broken_event}.`}</span>
          </div>
        )}
      </Card>
      <Card title="Events">
        <Loading error={ev.error} loading={ev.loading && !ev.data} />
        <DataTable rows={ev.data ?? []} maxHeight={620} columns={[
          { key: "event_id", label: "#", align: "right" },
          { key: "occurred_at", label: "When", render: (e) => fmt.dateTime(e.occurred_at) },
          { key: "actor", label: "Actor", render: (e) => <span>{e.actor} <span className="text-xs text-gray-500">{e.actor_role ?? ""}</span></span> },
          { key: "action", label: "Action", render: (e) => <span className="font-mono text-xs">{e.action}</span> },
          { key: "object_ref", label: "Object", render: (e) => <span className="text-xs">{e.object_ref ?? ""}</span> },
          { key: "outcome", label: "Outcome", render: (e) => <Status value={e.outcome === "success" ? "ok" : "fail"} /> },
          { key: "detail", label: "Detail", render: (e) => <span className="font-mono text-[11px] text-gray-600">{e.detail ? JSON.stringify(e.detail).slice(0, 80) : ""}</span> },
          { key: "hash_prefix", label: "Hash", render: (e) => <span className="font-mono text-[11px] text-gray-500">{e.hash_prefix}</span> },
        ]} />
      </Card>
    </>
  );
}
