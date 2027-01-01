// Thin API client. The JWT lives in sessionStorage (cleared when the tab closes) and is
// sent as a Bearer token. Production hardening: move to an HttpOnly, SameSite=strict cookie
// issued by a backend-for-frontend, so script cannot read the token.

export type Me = {
  username: string;
  display_name: string;
  roles: string[];
  permissions: string[];
  db_role: string;
  org_scope: string[];
};

const TOKEN_KEY = "ridwip.token";

export function getToken(): string | null {
  if (typeof window === "undefined") return null;
  return sessionStorage.getItem(TOKEN_KEY);
}

export function setToken(token: string | null) {
  if (token) sessionStorage.setItem(TOKEN_KEY, token);
  else sessionStorage.removeItem(TOKEN_KEY);
}

export class ApiError extends Error {
  constructor(public status: number, message: string) {
    super(message);
  }
}

export async function api<T = unknown>(path: string, init: RequestInit = {}): Promise<T> {
  const token = getToken();
  const res = await fetch(`/api${path}`, {
    ...init,
    headers: {
      "Content-Type": "application/json",
      ...(token ? { Authorization: `Bearer ${token}` } : {}),
      ...(init.headers ?? {}),
    },
  });
  if (res.status === 401 && typeof window !== "undefined" && !path.startsWith("/auth/login")) {
    setToken(null);
    window.location.href = "/";
  }
  if (!res.ok) {
    let detail = res.statusText;
    try {
      const body = await res.json();
      detail = typeof body.detail === "string" ? body.detail : JSON.stringify(body.detail);
    } catch {
      /* not JSON */
    }
    throw new ApiError(res.status, detail);
  }
  const type = res.headers.get("content-type") ?? "";
  return (type.includes("application/json") ? res.json() : res.text()) as Promise<T>;
}

export async function download(path: string, filename: string) {
  const token = getToken();
  const res = await fetch(`/api${path}`, { headers: token ? { Authorization: `Bearer ${token}` } : {} });
  if (!res.ok) throw new ApiError(res.status, res.statusText);
  const url = URL.createObjectURL(await res.blob());
  const a = document.createElement("a");
  a.href = url;
  a.download = filename;
  a.click();
  URL.revokeObjectURL(url);
}

export const fmt = {
  int: (v: unknown) => (v === null || v === undefined ? "-" : Math.round(Number(v)).toLocaleString("en-GB")),
  num: (v: unknown, d = 1) =>
    v === null || v === undefined ? "-" : Number(v).toLocaleString("en-GB", { minimumFractionDigits: d, maximumFractionDigits: d }),
  pct: (v: unknown) => (v === null || v === undefined ? "-" : `${Number(v).toFixed(1)}%`),
  usd: (v: unknown) =>
    v === null || v === undefined ? "-" : Number(v).toLocaleString("en-GB", { style: "currency", currency: "USD", maximumFractionDigits: 0 }),
  compact: (v: unknown) =>
    v === null || v === undefined ? "-" : Intl.NumberFormat("en-GB", { notation: "compact", maximumFractionDigits: 1 }).format(Number(v)),
  month: (s: string) => new Date(s + (s.length === 10 ? "T00:00:00" : "")).toLocaleDateString("en-GB", { month: "short", year: "2-digit" }),
  bytes: (v: unknown) => {
    if (v === null || v === undefined) return "-";
    let n = Number(v), i = 0;
    const u = ["B", "KB", "MB", "GB", "TB"];
    while (n >= 1024 && i < u.length - 1) { n /= 1024; i++; }
    return `${n.toFixed(n < 10 && i ? 1 : 0)} ${u[i]}`;
  },
  dateTime: (s: string | null | undefined) => (s ? new Date(s).toLocaleString("en-GB") : "-"),
};
