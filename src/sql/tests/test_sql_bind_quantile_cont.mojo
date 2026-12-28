# =============================================================================
# Direct tests of binding quantile_cont(x, q) (sql_bind_agg_expr), through the
# binder's entry (sql_binder.bind_statement)
# =============================================================================
#
# Every query binds against a parquet table registered with a given schema
# (`add_parquet` opens no file) and `NoParquetFooters`, so no test reads a
# file. What each test proves:
#   test_quantile_cont_binds_its_fraction_as_a_float_literal
#       `quantile_cont(v, 0.25)` binds to a QUANTILE_CONT aggregate whose
#       slot 1 is the FLOAT64 literal 0.25, ungrouped; an integer fraction
#       (`1`) is folded to the FLOAT64 literal 1.0, grouped.
#   test_quantile_cont_refuses_what_it_cannot_serve
#       one argument and three arguments are refused by arity; a fraction
#       above 1, below 0 (negated) or an integer 2 is refused with DuckDB's
#       range message; a column, an expression and a list of fractions are
#       each refused by name.

from std.testing import TestSuite, assert_equal

from arrow.arrow_types import ArrowType
from arrow.schema import Field, SchemaBuilder

from sql.sql_bind_parquet import NoParquetFooters
from sql.sql_binder import bind_statement
from sql.sql_catalog import SqlCatalog
from sql.sql_parser import parse_sql
from sql.sql_token import tokenize


def _catalog() -> SqlCatalog:
    """t(k INT64 NOT NULL, v FLOAT64, g INT64): no file is opened."""
    var cat = SqlCatalog()
    var t = SchemaBuilder()
    t.add_field(Field(String("k"), ArrowType.INT64, False))
    t.add_field(Field(String("v"), ArrowType.FLOAT64, True))
    t.add_field(Field(String("g"), ArrowType.INT64, True))
    cat.add_parquet(String("t"), String("t.parquet"), t.build())
    return cat^


def _got(sql: String) raises -> String:
    """The bound plan's text, or `ERR: ` and the binder's message."""
    var cat = _catalog()
    try:
        var bound = bind_statement(parse_sql(tokenize(sql)), cat, NoParquetFooters())
        return String(bound.take_plan())
    except e:
        return String("ERR: ") + String(e)


def _check(sql: String, want: String) raises:
    assert_equal(_got(sql), want, sql)


def test_quantile_cont_binds_its_fraction_as_a_float_literal() raises:
    var scan = "    Scan(path=\"t.parquet\", type=PARQUET, source_kind=COLUMNAR)\n"
    _check(
        "SELECT quantile_cont(v, 0.25) FROM t",
        "Project(exprs=[ColRef(quantile_cont(v, 0.25))])\n"
        "  Aggregate(group_by=[], aggs=[QUANTILE_CONT(ColRef(v), Literal(ScalarValue(float64, 0.25))).alias(\"quantile_cont(v, 0.25)\")])\n"
        + scan
    )
    _check(
        "SELECT k, quantile_cont(v, 1) FROM t GROUP BY k",
        "Project(exprs=[ColRef(k), ColRef(quantile_cont(v, 1))])\n"
        "  Aggregate(group_by=[ColRef(k)], aggs=[QUANTILE_CONT(ColRef(v), Literal(ScalarValue(float64, 1.0))).alias(\"quantile_cont(v, 1)\")])\n"
        + scan
    )


def test_quantile_cont_refuses_what_it_cannot_serve() raises:
    _check(
        "SELECT quantile_cont(v) FROM t",
        "ERR: SQL bind error: quantile_cont() expects exactly 2 arguments"
        " — quantile_cont(x, q) with q a constant in [0, 1]"
    )
    _check(
        "SELECT quantile_cont(v, 0.5, 0.7) FROM t",
        "ERR: SQL bind error: quantile_cont() expects exactly 2 arguments"
        " — quantile_cont(x, q) with q a constant in [0, 1]"
    )
    _check(
        "SELECT quantile_cont(v, 1.5) FROM t",
        "ERR: SQL bind error: QUANTILE can only take parameters in the range [0, 1]"
    )
    _check(
        "SELECT quantile_cont(v, -0.5) FROM t",
        "ERR: SQL bind error: QUANTILE can only take parameters in the range [0, 1]"
    )
    _check(
        "SELECT quantile_cont(v, 2) FROM t",
        "ERR: SQL bind error: QUANTILE can only take parameters in the range [0, 1]"
    )
    _check(
        "SELECT quantile_cont(v, g) FROM t",
        "ERR: SQL not supported: the fraction of quantile_cont must be a constant"
        " number (an integer or decimal literal, optionally negated), not a"
        " column or an expression"
    )
    _check(
        "SELECT quantile_cont(v, 0.5 + 0.25) FROM t",
        "ERR: SQL not supported: the fraction of quantile_cont must be a constant"
        " number (an integer or decimal literal, optionally negated), not a"
        " column or an expression"
    )
    _check(
        "SELECT quantile_cont(v, list_value(0.25, 0.75)) FROM t",
        "ERR: SQL not supported: quantile_cont with a list of fractions"
        " (quantile_cont(x, [0.25, 0.75])); pass one constant fraction"
    )


def main() raises:
    TestSuite.discover_tests[__functions_in_module()]().run()
