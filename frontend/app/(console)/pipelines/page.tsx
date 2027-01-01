"use client";
import { useState } from "react";
import { can, useMe } from "@/components/shell";
import { btn, btnGhost, Card, DataTable, Loading, PageHeader, Status, useApi } from "@/components/ui";
import { api, fmt } from "@/lib/api";

type Run = { run_id: number; pipeline: string; mode: string; status: string; triggered_by: string; started_at: string;
  finished_at: string | null; seconds: number; error_message: string | null; failed_attempts: number };
type Detail = {
  run: Run;
  tasks: { task_name: string; attempt: number; status: string; rows_in: number | null; rows_out: number | null; message: string | null; seconds: number | null }[];
  reconciliation: { entity: string; source_count: number; bronze_count: number; silver_count: number; quarantined_count: number; gold_count: number; status: string }[];
  files: { file_name: string; status: string; reason: string | null; row_count: number | null }[];
};

export default function Pipelines() {
  const me = useMe();
  const runs = useApi<Run[]>("/pipelines/runs");
  const [sel, setSel] = useState<number | null>(null);
  const detail = useApi<Detail>(sel ? `/pipelines/runs/${sel}` : null);
  const [msg, setMsg] = useState<string | null>(null);

  async function trigger(mode: string) {
    setMsg(null);
    try {
      await api("/pipelines/run", { method: "POST", body: JSON.stringify({ mode }) });
      setMsg(`${mode} run accepted; refresh in a few seconds.`);
      setTimeout(runs.reload, 3000);
    } catch (e) { setMsg((e as Error).message); }
  }

  return (
    <>
      <PageHeader title="Pipelines"
        description="Daily batch: extract -> Bronze -> Silver (standardise, de-duplicate, resolve entities) -> Gold (dimensions, facts) -> marts -> quality gate -> reconciliation."
        actions={can(me, "pipelines:run") && (
          <div className="flex gap-2">
            <button className={btn} onClick={() => trigger("incremental")}>Run incremental</button>
            <button className={btnGhost} onClick={() => trigger("full")}>Full refresh</button>
          </div>
        )} />
      {msg && <div className="mb-3 rounded border border-blue-200 bg-blue-50 p-2 text-sm">{msg}</div>}
      <Loading error={runs.error} loading={runs.loading && !runs.data} />
      <div className="grid gap-4 xl:grid-cols-[1fr_1.3fr]">
        <Card title="Run history" subtitle="Select a run to see its tasks" actions={<button className={btnGhost} onClick={runs.reload}>Refresh</button>}>
          <DataTable rows={runs.data ?? []} onRowClick={(r) => setSel(r.run_id)} columns={[
            { key: "run_id", label: "Run" },
            { key: "mode", label: "Mode" },
            { key: "status", label: "Status", render: (r) => <Status value={r.status} /> },
            { key: "triggered_by", label: "By" },
            { key: "started_at", label: "Started", render: (r) => fmt.dateTime(r.started_at) },
            { key: "seconds", label: "Seconds", align: "right" },
            { key: "failed_attempts", label: "Retries", align: "right" },
          ]} />
        </Card>
        <div className="space-y-4">
          {!sel && <Card><p className="text-sm text-gray-500">Select a run.</p></Card>}
          {detail.data && (
            <>
              <Card title={`Run #${detail.data.run.run_id} tasks`} subtitle={detail.data.run.error_message ?? undefined}>
                <DataTable rows={detail.data.tasks} columns={[
                  { key: "task_name", label: "Task" },
                  { key: "attempt", label: "Try", align: "right" },
                  { key: "status", label: "Status", render: (t) => <Status value={t.status} /> },
                  { key: "rows_out", label: "Rows", align: "right", render: (t) => fmt.int(t.rows_out) },
                  { key: "seconds", label: "Seconds", align: "right" },
                  { key: "message", label: "Message", render: (t) => <span className="text-xs text-gray-600">{t.message ?? ""}</span> },
                ]} />
              </Card>
              <Card title="Reconciliation" subtitle="Source -> Bronze -> Silver (+ quarantine) -> Gold">
                <DataTable rows={detail.data.reconciliation} empty="No reconciliation for this run" columns={[
                  { key: "entity", label: "Entity" },
                  { key: "source_count", label: "Source", align: "right" },
                  { key: "bronze_count", label: "Bronze", align: "right" },
                  { key: "silver_count", label: "Silver", align: "right" },
                  { key: "quarantined_count", label: "Quarantined", align: "right" },
                  { key: "gold_count", label: "Gold", align: "right" },
                  { key: "status", label: "Result", render: (x) => <Status value={x.status} /> },
                ]} />
              </Card>
              {detail.data.files.length > 0 && (
                <Card title="File receipts">
                  <DataTable rows={detail.data.files} columns={[
                    { key: "file_name", label: "File" },
                    { key: "status", label: "Status", render: (f) => <Status value={f.status} /> },
                    { key: "row_count", label: "Rows", align: "right" },
                    { key: "reason", label: "Reason" },
                  ]} />
                </Card>
              )}
            </>
          )}
        </div>
      </div>
    </>
  );
}
