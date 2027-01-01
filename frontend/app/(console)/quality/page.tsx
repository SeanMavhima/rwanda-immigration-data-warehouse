"use client";
import { useState } from "react";
import { LineChart } from "@/components/charts";
import { Card, DataTable, Kpi, Loading, PageHeader, Status, useApi } from "@/components/ui";
import { fmt } from "@/lib/api";

type Rule = { rule_code: string; dq_dimension: string; layer: string; target_table: string; description: string; threshold_pct: number;
  severity: string; total_count: number | null; failed_count: number | null; pass_pct: number | null; passed: boolean | null; executed_at: string | null; error_message: string | null };
type Summary = { overall_score: number | null; rules: Rule[]; by_dimension: { dq_dimension: string; avg_pass_pct: number; rules: number; rules_passed: number }[];
  trend: { run_id: number; executed_at: string; avg_pass_pct: number; failed_rules: number }[] };

export default function Quality() {
  const s = useApi<Summary>("/dq/summary");
  const [rule, setRule] = useState<string | null>(null);
  const hist = useApi<{ run_id: number; executed_at: string; pass_pct: number; failed_count: number; passed: boolean }[]>(rule ? `/dq/rules/${rule}/history` : null);
  const d = s.data;
  return (
    <>
      <PageHeader title="Data quality"
        description="Rules run after each load across completeness, validity, uniqueness, consistency, timeliness and accuracy. A failing critical rule blocks publication of the marts (quality gate)." />
      <Loading error={s.error} loading={s.loading && !d} />
      {d && (
        <>
          <div className="mb-4 grid grid-cols-2 gap-3 lg:grid-cols-6">
            <Kpi label="Overall score" value={fmt.pct(d.overall_score)} sub={`${d.rules.filter((r) => r.passed).length}/${d.rules.length} passing`} />
            {d.by_dimension.slice(0, 5).map((x) => (
              <Kpi key={x.dq_dimension} label={x.dq_dimension} value={fmt.pct(x.avg_pass_pct)} sub={`${x.rules_passed}/${x.rules} rules`} />
            ))}
          </div>
          <Card title="Rules (latest result)" subtitle="Select a rule to see its history">
            <DataTable rows={d.rules} onRowClick={(r) => setRule(r.rule_code)} columns={[
              { key: "rule_code", label: "Rule" },
              { key: "dq_dimension", label: "Dimension" },
              { key: "target_table", label: "Target" },
              { key: "description", label: "Description", render: (r) => <span className="text-xs">{r.description}</span> },
              { key: "severity", label: "Severity" },
              { key: "pass_pct", label: "Pass %", align: "right", render: (r) => fmt.num(r.pass_pct, 2) },
              { key: "threshold_pct", label: "Threshold", align: "right", render: (r) => fmt.num(r.threshold_pct, 1) },
              { key: "failed_count", label: "Failed rows", align: "right", render: (r) => fmt.int(r.failed_count) },
              { key: "passed", label: "Result", render: (r) => <Status value={r.passed === null ? "skipped" : r.passed ? "pass" : "fail"} /> },
            ]} />
          </Card>
          <div className="mt-4 grid gap-4 xl:grid-cols-2">
            <Card title="Average pass rate by run">
              <LineChart xFormat={(x) => `#${x}`} series={[{ name: "Average pass %", points: d.trend.map((t) => ({ x: String(t.run_id).padStart(6, "0"), y: Number(t.avg_pass_pct) })) }]} />
            </Card>
            <Card title={rule ? `History: ${rule}` : "Rule history"}>
              {rule ? (
                <DataTable rows={hist.data ?? []} columns={[
                  { key: "run_id", label: "Run" },
                  { key: "executed_at", label: "Executed", render: (h) => fmt.dateTime(h.executed_at) },
                  { key: "pass_pct", label: "Pass %", align: "right", render: (h) => fmt.num(h.pass_pct, 2) },
                  { key: "failed_count", label: "Failed", align: "right" },
                  { key: "passed", label: "Result", render: (h) => <Status value={h.passed ? "pass" : "fail"} /> },
                ]} />
              ) : <p className="text-sm text-gray-500">Select a rule above.</p>}
            </Card>
          </div>
        </>
      )}
    </>
  );
}
