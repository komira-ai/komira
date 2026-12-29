# =============================================================================
# STRUCT field access in the binder: `s.field` and `unnest(s)`
# =============================================================================
#
# Each query is bound with `plan_from_sql` over a catalog table
# `t(id INT64, u STRUCT(name STRING, age INT64), n INT64)` (plus `u` as a
# second table with a plain column named `name`); the test compares the plan
# text, the result column names, or the binder's message.

from std.testing import TestSuite, assert_equal

from arrow.arrow_types import ArrowType
from arrow.schema import Field, SchemaBuilder
from sql.sql_bind_parquet import NoParquetFooters
from sql.sql_catalog import SqlCatalog
from sql.sql_frontend import plan_from_sql

comptime _SCAN_T = "Scan(path=\"t.parquet\", type=PARQUET, source_kind=COLUMNAR)\n"


def _catalog() raises -> SqlCatalog:
    var cat = SqlCatalog()
    var t = SchemaBuilder()
    t.add_field(Field(String("id"), ArrowType.INT64, False))
    var u = Field(String("u"), ArrowType.STRUCT, True)
    u.add_child(String("name"), ArrowType.STRING, True)
    u.add_child(String("age"), ArrowType.INT64, True)
    t.add_field(u^)
    t.add_field(Field(String("n"), ArrowType.INT64, True))
    cat.add_parquet(String("t"), String("t.parquet"), t.build())
    var w = SchemaBuilder()
    w.add_field(Field(String("name"), ArrowType.STRING, True))
    cat.add_parquet(String("u"), String("u.parquet"), w.build())
    return cat^


def _got(sql: String) raises -> String:
    """The plan text of `sql`, or `ERR: ` and the binder's message."""
    var cat = _catalog()
    try:
        var plan = plan_from_sql(sql, cat, NoParquetFooters())
        return String(plan)
    except e:
        return String("ERR: ") + String(e)


def _names(sql: String) raises -> String:
    """The result column names of `sql`, comma separated."""
    var cat = _catalog()
    var plan = plan_from_sql(sql, cat, NoParquetFooters())
    var out = String("")
    for i in range(plan.output_schema.num_columns()):
        if i > 0:
            out += ","
        out += plan.output_schema.field_name(i)
    return out


def test_struct_field_reference_is_named_by_the_field() raises:
    assert_equal(_names("SELECT id, u.name, u.age FROM t"), "id,name,age")
    assert_equal(_names("SELECT u.name AS who FROM t"), "who")
    assert_equal(_names("SELECT U.NAME FROM t"), "name")


def test_struct_field_reference_binds_to_struct_field() raises:
    assert_equal(
        _got("SELECT u.age FROM t"),
        "Project(exprs=[Alias(StructField(ColRef(u), \"age\"), \"age\")])\n  " + _SCAN_T,
    )


def test_struct_field_reference_in_where() raises:
    assert_equal(
        _got("SELECT id FROM t WHERE u.name = 'ana'"),
        "Project(exprs=[ColRef(id)])\n"
        "  Filter(predicate=BinaryOp(EQ, StructField(ColRef(u), \"name\"), Literal(ScalarValue(utf8, \"ana\"))))\n"
        "    " + _SCAN_T,
    )


def test_relation_alias_wins_over_a_struct_column() raises:
    # `u` is both a table (with column `name`) and a struct column of `t`:
    # the table answers `u.name`.
    assert_equal(
        _got("SELECT u.name FROM u"),
        "Project(exprs=[ColRef(name)])\n  Scan(path=\"u.parquet\", type=PARQUET, source_kind=COLUMNAR)\n",
    )


def test_struct_column_answers_when_the_table_alias_lacks_the_field() raises:
    # In `FROM t, u` the relation `u` has `name`, so it wins; `u.age` is not
    # a column of relation `u`, so the struct column `u` of `t` answers.
    assert_equal(_names("SELECT u.age FROM t, u"), "age")


def test_missing_struct_field_is_refused_by_name() raises:
    assert_equal(
        _got("SELECT u.zip FROM t"),
        "ERR: SQL bind error: the struct column 'u' has no field 'zip'; its fields are: name, age",
    )


def test_field_of_a_non_struct_column_is_an_unknown_column() raises:
    assert_equal(
        _got("SELECT n.x FROM t"),
        "ERR: SQL bind error: unknown column 'n.x'",
    )


def test_unnest_struct_expands_to_one_column_per_field() raises:
    assert_equal(_names("SELECT id, unnest(u) FROM t"), "id,name,age")
    assert_equal(_names("SELECT unnest(t.u) FROM t"), "name,age")
    assert_equal(
        _got("SELECT unnest(u) FROM t"),
        "Project(exprs=[Alias(StructField(ColRef(u), \"name\"), \"name\"), Alias(StructField(ColRef(u), \"age\"), \"age\")])\n  " + _SCAN_T,
    )


def test_unnest_of_a_non_struct_is_refused_by_name() raises:
    # Neither a LIST nor a STRUCT column: the LIST binder (sql_bind_unnest),
    # which takes every unnest that is not over a STRUCT column, names the type.
    var want = "ERR: SQL bind error: unnest(...) takes a list or a STRUCT column, and the argument of `unnest(n)` is " + String(ArrowType.INT64)
    var want_sum = "ERR: SQL bind error: unnest(...) takes a list or a STRUCT column, and the argument of `unnest((n + 1))` is " + String(ArrowType.INT64)
    assert_equal(_got("SELECT unnest(n) FROM t"), want)
    assert_equal(_got("SELECT unnest(n + 1) FROM t"), want_sum)


def test_unnest_outside_the_select_list_is_refused_by_name() raises:
    var want = "ERR: SQL not supported: unnest(...) is served only as a whole SELECT item: `SELECT unnest(list) [AS name] FROM ...` gives a row per element and `SELECT unnest(s) FROM ...` over a STRUCT column a column per field; it cannot be nested in an expression or used outside the SELECT list"
    assert_equal(_got("SELECT id FROM t WHERE unnest(u) = 1"), want)
    assert_equal(_got("SELECT unnest(u).name FROM t").startswith("ERR: "), True)


def test_unnest_with_an_alias_is_refused_by_name() raises:
    assert_equal(
        _got("SELECT unnest(u) AS z FROM t"),
        "ERR: SQL not supported: unnest(...) AS z — an unnest of a struct expands to one column per field, each named by the field, so there is no single column to alias",
    )


def test_struct_extract_still_binds() raises:
    assert_equal(
        _got("SELECT struct_extract(u, 'name') FROM t"),
        "Project(exprs=[StructField(ColRef(u), \"name\")])\n  " + _SCAN_T,
    )


def main() raises:
    TestSuite.discover_tests[__functions_in_module()]().run()
