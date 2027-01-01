"""Query explorer guard: allow single read-only SELECT statements only.

Defence in depth (all layers must be bypassed for harm):
  1. this lexical guard: one statement, SELECT/WITH only, and no blocked keywords or
     functions outside string literals (blocks DDL, DML, transaction control,
     configuration changes such as set_config, which could alter the RLS scope,
     file and network access, and sleep-based denial of service)
  2. the user SQL is wrapped as a sub-query with a row LIMIT
  3. it executes in a READ ONLY transaction as ridwip_query_ro (SELECT-only grants,
     no person keys, RLS on facts, role-level statement_timeout)
  4. a per-request statement_timeout
"""
from __future__ import annotations

import re
from dataclasses import dataclass

BLOCKED_KEYWORDS = {
    "insert", "update", "delete", "merge", "upsert", "drop", "alter", "create", "truncate", "grant", "revoke",
    "copy", "call", "do", "vacuum", "analyze", "analyse", "refresh", "lock", "set", "reset", "listen", "notify",
    "unlisten", "prepare", "execute", "deallocate", "discard", "begin", "commit", "rollback", "savepoint",
    "release", "cluster", "reindex", "comment", "security", "into", "load", "import", "checkpoint",
}
BLOCKED_FUNCTIONS = {
    "set_config", "pg_sleep", "pg_sleep_for", "pg_sleep_until", "pg_read_file", "pg_read_binary_file",
    "pg_ls_dir", "pg_stat_file", "lo_import", "lo_export", "lo_get", "dblink", "dblink_exec", "pg_terminate_backend",
    "pg_cancel_backend", "pg_reload_conf", "pg_rotate_logfile", "query_to_xml", "query_to_xml_and_xmlschema",
    "table_to_xml", "cursor_to_xml", "pg_advisory_lock", "pg_advisory_xact_lock", "txid_current", "nextval", "setval",
    "current_setting", "pg_logical_emit_message", "pg_notify",
}


class QueryRejected(ValueError):
    pass


@dataclass(frozen=True)
class GuardedQuery:
    text: str


def _strip(sql_text: str) -> str:
    """Remove comments and replace string-literal contents (keywords inside strings are harmless)."""
    out, i, n = [], 0, len(sql_text)
    while i < n:
        ch = sql_text[i]
        if sql_text.startswith("--", i):
            j = sql_text.find("\n", i)
            i = n if j < 0 else j
            out.append(" ")
        elif sql_text.startswith("/*", i):
            j = sql_text.find("*/", i + 2)
            if j < 0:
                raise QueryRejected("unterminated comment")
            i = j + 2
            out.append(" ")
        elif ch == "'":
            j = i + 1
            while True:
                j = sql_text.find("'", j)
                if j < 0:
                    raise QueryRejected("unterminated string literal")
                if sql_text.startswith("''", j):
                    j += 2
                    continue
                break
            out.append("''")
            i = j + 1
        elif ch == "$":
            m = re.match(r"\$[A-Za-z_]*\$", sql_text[i:])
            if m:
                raise QueryRejected("dollar-quoted strings are not allowed")
            out.append(ch)
            i += 1
        elif ch == '"':
            j = sql_text.find('"', i + 1)
            if j < 0:
                raise QueryRejected("unterminated quoted identifier")
            out.append(sql_text[i + 1:j].lower())     # "SET_CONFIG" must not evade the function check
            i = j + 1
        else:
            out.append(ch)
            i += 1
    return "".join(out)


def guard(sql_text: str, max_length: int = 20_000) -> GuardedQuery:
    if not sql_text or not sql_text.strip():
        raise QueryRejected("empty query")
    if len(sql_text) > max_length:
        raise QueryRejected("query too long")
    if re.search(r"\b[uU]&['\"]", sql_text):
        raise QueryRejected("unicode-escape literals are not allowed")
    stripped = _strip(sql_text).strip()
    body = stripped.rstrip(";").strip()
    if ";" in body:
        raise QueryRejected("only a single statement is allowed")
    tokens = re.findall(r"[A-Za-z_][A-Za-z0-9_$]*", body)
    if not tokens or tokens[0].lower() not in {"select", "with"}:
        raise QueryRejected("only SELECT or WITH ... SELECT queries are allowed")
    lowered = [t.lower() for t in tokens]
    bad = sorted(set(lowered) & BLOCKED_KEYWORDS)
    if bad:
        raise QueryRejected(f"blocked keyword(s): {', '.join(bad)}")
    calls = {m.lower() for m in re.findall(r"([A-Za-z_][A-Za-z0-9_]*)\s*\(", body)}
    bad_fn = sorted(calls & BLOCKED_FUNCTIONS)
    if bad_fn:
        raise QueryRejected(f"blocked function(s): {', '.join(bad_fn)}")
    if re.search(r"\b(pg_catalog\.)?pg_(authid|shadow|user_mappings)\b", body, re.I):
        raise QueryRejected("system credential catalogs are not allowed")
    # Keep the ORIGINAL text (string literals intact), minus a trailing semicolon.
    original = sql_text.strip()
    while original.endswith(";"):
        original = original[:-1].rstrip()
    return GuardedQuery(original)
