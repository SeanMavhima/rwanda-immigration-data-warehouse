"""Unit tests for the lexical SQL guard (no database needed)."""
import pytest

from app.services.query_guard import QueryRejected, guard

ALLOWED = [
    "SELECT 1",
    "select * from gold.dim_date limit 5;",
    "WITH x AS (SELECT 1 AS a) SELECT a FROM x",
    "SELECT 'drop table x' AS literal_is_fine",
    "-- comment with delete\nSELECT count(*) FROM mart_ops.application_monthly",
]

BLOCKED = [
    ("DROP TABLE gold.dim_date", "only SELECT"),
    ("SELECT 1; DROP TABLE gold.dim_date", "single statement"),
    ("SELECT 1; SELECT 2", "single statement"),
    ("WITH d AS (DELETE FROM gold.dim_date RETURNING *) SELECT * FROM d", "blocked keyword"),
    ("SELECT * INTO new_table FROM gold.dim_date", "blocked keyword"),
    ("SELECT pg_sleep(10)", "blocked function"),
    ("SELECT set_config('ridwip.org_scope','ALL',false)", "blocked function"),
    ("SELECT current_setting('ridwip.pepper')", "blocked function"),
    ("SELECT pg_read_file('/etc/passwd')", "blocked function"),
    ("SELECT * FROM pg_authid", "credential"),
    ("SELECT U&'\\0064rop'", "unicode"),
    ("SELECT 1 /* ; */ ; DELETE FROM x", "single statement"),
    ("", "empty"),
    ("SELECT nextval('silver.person_uid_seq')", "blocked function"),
]


@pytest.mark.parametrize("sql", ALLOWED)
def test_allowed(sql):
    assert guard(sql).text.lower().lstrip().startswith(("select", "with", "--"))


@pytest.mark.parametrize("sql,reason", BLOCKED)
def test_blocked(sql, reason):
    with pytest.raises(QueryRejected) as e:
        guard(sql)
    assert reason.split()[0].lower() in str(e.value).lower()


def test_trailing_semicolons_removed():
    assert guard("SELECT 1;;").text == "SELECT 1"


def test_length_limit():
    with pytest.raises(QueryRejected):
        guard("SELECT " + "1," * 20_000 + "1")
