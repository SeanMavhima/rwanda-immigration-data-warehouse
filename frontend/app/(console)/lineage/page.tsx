"use client";
import { useMemo, useState } from "react";
import { Card, input, Loading, PageHeader, useApi } from "@/components/ui";

type G = { nodes: { id: string; layer: string }[]; edges: { from_dataset: string; to_dataset: string; transform_job: string }[] };
// Reference data sits in the conformed (Silver) column so its edges into Gold do not cross a column.
const COLUMNS = ["source", "bronze", "silver", "gold", "mart", "semantic", "dashboard"];
const colOf = (layer: string) => (layer === "ref" ? "silver" : layer);

export default function Lineage() {
  const [focus, setFocus] = useState("");
  const g = useApi<G>(`/catalog/lineage${focus ? `?dataset=${encodeURIComponent(focus)}&depth=4` : ""}`);
  const all = useApi<G>("/catalog/lineage");
  const [hover, setHover] = useState<string | null>(null);

  const layout = useMemo(() => {
    if (!g.data) return null;
    const cols = COLUMNS.filter((c) => g.data!.nodes.some((n) => colOf(n.layer) === c));
    const other = [...new Set(g.data.nodes.map((n) => colOf(n.layer)))].filter((l) => !COLUMNS.includes(l));
    const order = [...cols, ...other];
    const W = 210, H = 26, gapX = 60;
    const pos = new Map<string, { x: number; y: number }>();
    let maxRows = 0;
    order.forEach((layer, ci) => {
      const ns = g.data!.nodes.filter((n) => colOf(n.layer) === layer)
        .sort((a, b) => (a.layer === "ref" ? 1 : 0) - (b.layer === "ref" ? 1 : 0) || a.id.localeCompare(b.id));
      maxRows = Math.max(maxRows, ns.length);
      ns.forEach((n, ri) => pos.set(n.id, { x: ci * (W + gapX), y: 24 + ri * (H + 8) }));
    });
    return { order, pos, W, H, gapX, width: order.length * (W + gapX), height: 40 + maxRows * (H + 8) };
  }, [g.data]);

  const linked = (id: string) => !hover || id === hover || g.data!.edges.some((e) => (e.from_dataset === hover && e.to_dataset === id) || (e.to_dataset === hover && e.from_dataset === id));

  return (
    <>
      <PageHeader title="Data lineage" description="Dataset-level lineage from source systems to dashboards. Hover a node to highlight its neighbours; choose a focus dataset to show only its upstream and downstream graph."
        actions={
          <select className={input} value={focus} onChange={(e) => setFocus(e.target.value)}>
            <option value="">Full graph</option>
            {(all.data?.nodes ?? []).map((n) => <option key={n.id}>{n.id}</option>)}
          </select>
        } />
      <Loading error={g.error} loading={g.loading && !g.data} />
      {layout && g.data && (
        <Card>
          <div className="overflow-auto">
            <svg width={layout.width} height={layout.height} role="img" aria-label="Lineage graph">
              {layout.order.map((l, i) => (
                <text key={l} x={i * (layout.W + layout.gapX)} y={12} fontSize="11" fontWeight="600" fill="var(--text-secondary)">{l === "silver" ? "SILVER + REF" : l.toUpperCase()}</text>
              ))}
              {g.data.edges.map((e, i) => {
                const a = layout.pos.get(e.from_dataset), b = layout.pos.get(e.to_dataset);
                if (!a || !b) return null;
                const x1 = a.x + layout.W, y1 = a.y + layout.H / 2, x2 = b.x, y2 = b.y + layout.H / 2;
                const on = hover && (e.from_dataset === hover || e.to_dataset === hover);
                return <path key={i} d={`M${x1},${y1} C${x1 + 30},${y1} ${x2 - 30},${y2} ${x2},${y2}`} fill="none"
                  stroke={on ? "var(--series-1)" : "#c9ced6"} strokeWidth={on ? 2 : 1} opacity={hover && !on ? 0.25 : 1}>
                  <title>{`${e.from_dataset} -> ${e.to_dataset} (${e.transform_job})`}</title></path>;
              })}
              {g.data.nodes.map((n) => {
                const p = layout.pos.get(n.id)!;
                return (
                  <g key={n.id} transform={`translate(${p.x},${p.y})`} opacity={linked(n.id) ? 1 : 0.3}
                    onMouseEnter={() => setHover(n.id)} onMouseLeave={() => setHover(null)} onClick={() => setFocus(n.id)} className="cursor-pointer">
                    <rect width={layout.W} height={layout.H} rx="4" fill="#fff" stroke={n.id === focus ? "var(--series-1)" : "#9aa3af"} strokeWidth={n.id === focus ? 2 : 1} />
                    <text x="8" y="17" fontSize="11" fontFamily="ui-monospace, monospace" fill="#111827">{n.id.length > 30 ? n.id.slice(0, 29) + "..." : n.id}</text>
                    <title>{n.id}</title>
                  </g>
                );
              })}
            </svg>
          </div>
        </Card>
      )}
    </>
  );
}
