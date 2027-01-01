"use client";
import { ReactNode, useEffect, useState } from "react";
import { api, ApiError } from "@/lib/api";

export function Card({ title, subtitle, actions, children, className = "" }: {
  title?: string; subtitle?: string; actions?: ReactNode; children: ReactNode; className?: string;
}) {
  return (
    <section className={`rounded-lg border border-gray-200 bg-white p-4 shadow-[0_1px_2px_rgba(0,0,0,0.04)] ${className}`}>
      {(title || actions) && (
        <header className="mb-3 flex items-start justify-between gap-4">
          <div>
            {title && <h2 className="text-sm font-semibold text-gray-900">{title}</h2>}
            {subtitle && <p className="text-xs text-gray-500">{subtitle}</p>}
          </div>
          {actions}
        </header>
      )}
      {children}
    </section>
  );
}

export function Kpi({ label, value, sub, delta }: { label: string; value: string; sub?: string; delta?: number | null }) {
  return (
    <div className="rounded-lg border border-gray-200 bg-white p-4">
      <div className="text-xs font-medium text-gray-500">{label}</div>
      <div className="mt-1 text-2xl font-semibold text-gray-900">{value}</div>
      <div className="mt-0.5 flex gap-2 text-xs">
        {delta !== undefined && delta !== null && (
          <span className="text-gray-700">
            {delta >= 0 ? "▲" : "▼"} {Math.abs(delta).toFixed(1)}% vs prior 12m
          </span>
        )}
        {sub && <span className="text-gray-500">{sub}</span>}
      </div>
    </div>
  );
}

export function PageHeader({ title, description, actions }: { title: string; description?: string; actions?: ReactNode }) {
  return (
    <div className="mb-5 flex items-end justify-between gap-4">
      <div>
        <h1 className="text-xl font-semibold text-gray-900">{title}</h1>
        {description && <p className="mt-1 max-w-3xl text-sm text-gray-600">{description}</p>}
      </div>
      {actions}
    </div>
  );
}

const STATUS: Record<string, { color: string; icon: string; label?: string }> = {
  pass: { color: "var(--status-good)", icon: "✓", label: "Pass" },
  succeeded: { color: "var(--status-good)", icon: "✓" },
  match: { color: "var(--status-good)", icon: "✓" },
  ok: { color: "var(--status-good)", icon: "✓" },
  accepted: { color: "var(--status-good)", icon: "✓" },
  running: { color: "var(--status-warning)", icon: "◷" },
  warn: { color: "var(--status-warning)", icon: "!" },
  partial: { color: "var(--status-serious)", icon: "!" },
  skipped: { color: "#9ca3af", icon: "–" },
  duplicate: { color: "#9ca3af", icon: "=" },
  fail: { color: "var(--status-critical)", icon: "✕", label: "Fail" },
  failed: { color: "var(--status-critical)", icon: "✕" },
  mismatch: { color: "var(--status-critical)", icon: "✕" },
  rejected: { color: "var(--status-critical)", icon: "✕" },
  blocked: { color: "var(--status-critical)", icon: "✕" },
  error: { color: "var(--status-critical)", icon: "✕" },
};

// Status is never colour alone: icon + text label always accompany the colour.
export function Status({ value }: { value: string }) {
  const s = STATUS[value] ?? { color: "#9ca3af", icon: "•" };
  return (
    <span className="inline-flex items-center gap-1 whitespace-nowrap rounded-full border px-2 py-0.5 text-xs font-medium"
      style={{ borderColor: s.color, color: "#111827" }}>
      <span aria-hidden style={{ color: s.color }}>{s.icon}</span>{s.label ?? value}
    </span>
  );
}

export function Classification({ value }: { value: string }) {
  const tone: Record<string, string> = {
    PUBLIC: "bg-gray-100 text-gray-700", INTERNAL: "bg-blue-50 text-blue-800", CONFIDENTIAL: "bg-amber-50 text-amber-900",
    RESTRICTED: "bg-orange-100 text-orange-900", HIGHLY_RESTRICTED: "bg-red-100 text-red-900",
  };
  return <span className={`rounded px-1.5 py-0.5 text-[10px] font-semibold tracking-wide ${tone[value] ?? "bg-gray-100"}`}>{value}</span>;
}

export function DataTable<T extends Record<string, unknown>>({ rows, columns, onRowClick, empty = "No rows", maxHeight = 420 }: {
  rows: T[]; columns: { key: string; label: string; render?: (row: T) => ReactNode; align?: "right" }[];
  onRowClick?: (row: T) => void; empty?: string; maxHeight?: number;
}) {
  if (!rows.length) return <p className="py-6 text-center text-sm text-gray-500">{empty}</p>;
  return (
    <div className="overflow-auto rounded border border-gray-200" style={{ maxHeight }}>
      <table className="w-full text-sm">
        <thead className="sticky top-0 z-10 bg-gray-50">
          <tr>{columns.map((c) => <th key={c.key} className={`px-3 py-2 text-xs font-medium text-gray-600 ${c.align === "right" ? "text-right" : "text-left"}`}>{c.label}</th>)}</tr>
        </thead>
        <tbody>
          {rows.map((r, i) => (
            <tr key={i} onClick={onRowClick ? () => onRowClick(r) : undefined}
              className={`border-t border-gray-100 ${onRowClick ? "cursor-pointer hover:bg-blue-50/60" : ""}`}>
              {columns.map((c) => (
                <td key={c.key} className={`px-3 py-1.5 align-top ${c.align === "right" ? "text-right tabular" : ""}`}>
                  {c.render ? c.render(r) : String(r[c.key] ?? "-")}
                </td>
              ))}
            </tr>
          ))}
        </tbody>
      </table>
    </div>
  );
}

export function useApi<T>(path: string | null, deps: unknown[] = []) {
  const [data, setData] = useState<T | null>(null);
  const [error, setError] = useState<string | null>(null);
  const [loading, setLoading] = useState(false);
  const [tick, setTick] = useState(0);
  useEffect(() => {
    if (!path) return;
    let alive = true;
    setLoading(true);
    api<T>(path)
      .then((d) => { if (alive) { setData(d); setError(null); } })
      .catch((e: ApiError) => { if (alive) setError(`${e.status ?? ""} ${e.message}`); })
      .finally(() => { if (alive) setLoading(false); });
    return () => { alive = false; };
    // eslint-disable-next-line react-hooks/exhaustive-deps
  }, [path, tick, ...deps]);
  return { data, error, loading, reload: () => setTick((t) => t + 1) };
}

export function Loading({ error, loading }: { error: string | null; loading: boolean }) {
  if (error) return <div className="rounded border border-red-200 bg-red-50 p-3 text-sm text-red-900">Could not load: {error}</div>;
  if (loading) return <div className="p-4 text-sm text-gray-500">Loading...</div>;
  return null;
}

export const btn = "rounded-md bg-blue-700 px-3 py-1.5 text-sm font-medium text-white hover:bg-blue-800 disabled:opacity-50";
export const btnGhost = "rounded-md border border-gray-300 bg-white px-3 py-1.5 text-sm text-gray-800 hover:bg-gray-50 disabled:opacity-50";
export const input = "rounded-md border border-gray-300 bg-white px-2 py-1.5 text-sm focus:border-blue-600 focus:outline-none focus:ring-1 focus:ring-blue-600";
