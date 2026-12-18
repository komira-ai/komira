# =============================================================================
# Tests of operator and scalar-expression binding (sql_bind_expr, sql_bind_ops)
# =============================================================================
#
# Each query is parsed and its select items and WHERE predicate are bound with
# `_bind_scalar` against one table's schema; the test compares the bound
# expression text, or the binder's message.
#   1. `/` over two integers casts the left operand to DOUBLE and over a
#      float keeps a plain division; `//` over integers is `BIN_DIV` and over
#      a float or DECIMAL is the zero-guarded CASE; `%` is `BIN_MOD`.
#   2. `^` is `pow`, `^@` is starts_with over a literal (a column pattern is
#      refused), `||` is the NULL-propagating CASE over `concat` (a chain is one
#      CASE; a non-STRING operand is refused by name), LIKE / NOT LIKE / ILIKE lower the
#      pattern and the column for ILIKE.
#   3. Unary operators map to their own IR op (`-`, `@`, NOT, IS [NOT] NULL).
#   4. A NULL comparison operand binds on the right whatever side it was
#      written on; a projected NULL and `NULL = NULL` are refused.
#   5. An integer literal past BIGINT is served only facing a column in a
#      comparison, as a UINT64 literal; past UBIGINT, or projected, refused.
#   6. `CAST(<signed int col> AS <signed int>) <cmp> <literal that fits>`
#      drops the cast (nested casts too, and a moved `+ c` constant), but not
#      under NOT IN, not for a literal out of the target's range, and an IN
#      list strips one cast level only.
#   7. Literals of every kind, DATE validation (day of month, leap years,
#      malformed text), CASE typing (float promotion, typed NULL arms and
#      defaults, integer arms of different widths), and the scalar-position
#      refusals (aggregate in WHERE, a window where no window projection
#      computed it).

from std.testing import TestSuite, assert_equal, assert_false, assert_true

from arrow.arrow_types import ArrowType
from arrow.schema import Field, Schema, SchemaBuilder
from plan_expr.expr import Expr
from plan_expr.scalar_value import ScalarValue

from sql.sql_bind_expr import _bind_scalar, _unify_integer_arms
from sql.sql_bind_parquet import ParquetFacts
from sql.sql_bind_scope import CteScope, _build_bind_scope
from sql.sql_catalog import SqlCatalog
from sql.sql_parser import parse_sql
from sql.sql_token import tokenize


def _two(
    mut cat: SqlCatalog,
    name: String,
    c0: String,
    t0: ArrowType,
    c1: String,
    t1: ArrowType,
):
    """Register parquet table `name`(c0 NOT NULL, c1 NULL)."""
    var sb = SchemaBuilder()
    sb.add_field(Field(c0, t0, False))
    sb.add_field(Field(c1, t1, True))
    cat.add_parquet(name, name + ".parquet", sb.build())


def _catalog() raises -> SqlCatalog:
    """t(k, v, s, g, d, ts, i32, dc, b, f32, u64, j), u(k, w, s),
    iw(i8, i16, i32, i64, u8, u16, u32, u64, s), kk(k, a), mm(k, b), up(K, B),
    kk2(k, k_right): parquet tables with given schemas (no file is opened)."""
    var cat = SqlCatalog()
    var t = SchemaBuilder()
    t.add_field(Field(String("k"), ArrowType.INT64, False))
    t.add_field(Field(String("v"), ArrowType.FLOAT64, True))
    t.add_field(Field(String("s"), ArrowType.STRING, True))
    t.add_field(Field(String("g"), ArrowType.INT64, True))
    t.add_field(Field(String("d"), ArrowType.DATE32, True))
    t.add_field(Field.timestamp(String("ts"), ArrowType.TIMESTAMP_US, String(""), True))
    t.add_field(Field(String("i32"), ArrowType.INT32, True))
    t.add_field(Field.decimal128(String("dc"), 12, 2, True))
    t.add_field(Field(String("b"), ArrowType.BOOL, True))
    t.add_field(Field(String("f32"), ArrowType.FLOAT32, True))
    t.add_field(Field(String("u64"), ArrowType.UINT64, True))
    t.add_field(Field(String("j"), ArrowType.STRING, True))
    cat.add_parquet(String("t"), String("t.parquet"), t.build())
    var u = SchemaBuilder()
    u.add_field(Field(String("k"), ArrowType.INT64, False))
    u.add_field(Field(String("w"), ArrowType.INT64, True))
    u.add_field(Field(String("s"), ArrowType.STRING, True))
    cat.add_parquet(String("u"), String("u.parquet"), u.build())
    var iw = SchemaBuilder()
    iw.add_field(Field(String("i8"), ArrowType.INT8, True))
    iw.add_field(Field(String("i16"), ArrowType.INT16, True))
    iw.add_field(Field(String("i32"), ArrowType.INT32, True))
    iw.add_field(Field(String("i64"), ArrowType.INT64, True))
    iw.add_field(Field(String("u8"), ArrowType.UINT8, True))
    iw.add_field(Field(String("u16"), ArrowType.UINT16, True))
    iw.add_field(Field(String("u32"), ArrowType.UINT32, True))
    iw.add_field(Field(String("u64"), ArrowType.UINT64, True))
    iw.add_field(Field(String("s"), ArrowType.STRING, True))
    cat.add_parquet(String("iw"), String("iw.parquet"), iw.build())
    _two(cat, "kk", "k", ArrowType.INT64, "a", ArrowType.INT64)
    _two(cat, "mm", "k", ArrowType.INT64, "b", ArrowType.INT64)
    _two(cat, "up", "K", ArrowType.INT64, "B", ArrowType.INT64)
    _two(cat, "kk2", "k", ArrowType.INT64, "k_right", ArrowType.INT64)
    return cat^


def _got(sql: String) raises -> String:
    """Parse `sql` (one SELECT over one table), bind every select item and
    the WHERE predicate with `_bind_scalar` against the table's schema, and
    return the Project / Filter / Scan text of the result, or `ERR: ` and the
    binder's message."""
    var cat = _catalog()
    try:
        var st = parse_sql(tokenize(sql))
        var scope = _build_bind_scope(
            st.query.from_tables, st.query.joins, cat, CteScope(ParquetFacts())
        )
        var prebound = List[Expr]()
        var items = String("")
        for i in range(len(st.query.select_items)):
            ref item = st.query.select_items[i]
            var e = _bind_scalar(
                item.expr, scope.out_schema, scope, cat, CteScope(ParquetFacts()), prebound
            )
            if item.out_alias:
                e = Expr.alias(e^, item.out_alias.value())
            if i > 0:
                items += ", "
            items += String(e)
        var out = "Project(exprs=[" + items + "])\n"
        var pad = String("  ")
        if st.query.where_pred:
            var p = _bind_scalar(
                st.query.where_pred.value(), scope.out_schema, scope, cat,
                CteScope(ParquetFacts()), prebound,
            )
            out += pad + "Filter(predicate=" + String(p) + ")\n"
            pad += "  "
        return out + pad + "Scan(path=\"t.parquet\", type=PARQUET, source_kind=COLUMNAR)\n"
    except e:
        return String("ERR: ") + String(e)


def _check(sql: String, want: String) raises:
    assert_equal(_got(sql), want, sql)


def test_division_and_modulo() raises:
    _check(
        "SELECT k / 2 AS a, k // 2 AS b, k % 2 AS c, v / 2 AS d, v // 2 AS e, dc // 2 AS f FROM t",
        "Project(exprs=[Alias(BinaryOp(DIV, Cast(ColRef(k), float64), Literal(ScalarValue(int64, 2))), \"a\"), Alias(BinaryOp(DIV, ColRef(k), Literal(ScalarValue(int64, 2))), \"b\"), Alias(BinaryOp(MOD, ColRef(k), Literal(ScalarValue(int64, 2))), \"c\"), Alias(BinaryOp(DIV, ColRef(v), Literal(ScalarValue(int64, 2))), \"d\"), Alias(When(WHEN BinaryOp(EQ, Literal(ScalarValue(int64, 2)), Literal(ScalarValue(int64, 0))) THEN Literal(ScalarValue(null, float64)), ELSE BinaryOp(DIV, ColRef(v), Literal(ScalarValue(int64, 2)))), \"e\"), Alias(When(WHEN BinaryOp(EQ, Literal(ScalarValue(int64, 2)), Literal(ScalarValue(int64, 0))) THEN Literal(ScalarValue(null, float64)), ELSE BinaryOp(DIV, ColRef(dc), Literal(ScalarValue(int64, 2)))), \"f\")])\n"
        "  Scan(path=\"t.parquet\", type=PARQUET, source_kind=COLUMNAR)\n"
    )


def test_power_starts_with_concat_and_like() raises:
    _check(
        "SELECT k ^ 2 AS p, s ^@ 'a' AS sw FROM t",
        "Project(exprs=[Alias(MathFn2(op=1, ColRef(k), Literal(ScalarValue(int64, 2))), \"p\"), Alias(StringOp(STARTS_WITH, ColRef(s), \"a\"), \"sw\")])\n"
        "  Scan(path=\"t.parquet\", type=PARQUET, source_kind=COLUMNAR)\n"
    )
    _check(
        "SELECT s ^@ s FROM t",
        "ERR: SQL not supported: the `^@` (starts-with) operator's right operand must be a string literal — a per-row prefix is a different operation this predicate node cannot express"
    )
    _check(
        "SELECT s || 'x' FROM t",
        "Project(exprs=[When(WHEN UnaryOp(IS_NULL, ColRef(s)) THEN Literal(ScalarValue(null, utf8)), ELSE StringFnN(op=0, n=2, ColRef(s), Literal(ScalarValue(utf8, \"x\"))))])\n"
        "  Scan(path=\"t.parquet\", type=PARQUET, source_kind=COLUMNAR)\n"
    )
    _check(
        "SELECT s || ' ' || j AS c FROM t",
        "Project(exprs=[Alias(When(WHEN BinaryOp(OR, UnaryOp(IS_NULL, ColRef(s)), UnaryOp(IS_NULL, ColRef(j))) THEN Literal(ScalarValue(null, utf8)), ELSE StringFnN(op=0, n=3, ColRef(s), Literal(ScalarValue(utf8, \" \")), ColRef(j))), \"c\")])\n"
        "  Scan(path=\"t.parquet\", type=PARQUET, source_kind=COLUMNAR)\n"
    )
    _check(
        "SELECT 'a' || 'b' AS c FROM t",
        "Project(exprs=[Alias(StringFnN(op=0, n=2, Literal(ScalarValue(utf8, \"a\")), Literal(ScalarValue(utf8, \"b\"))), \"c\")])\n"
        "  Scan(path=\"t.parquet\", type=PARQUET, source_kind=COLUMNAR)\n"
    )
    _check(
        "SELECT 'a' || NULL AS c FROM t",
        "Project(exprs=[Alias(When(WHEN UnaryOp(IS_NULL, Literal(ScalarValue(null, utf8))) THEN Literal(ScalarValue(null, utf8)), ELSE StringFnN(op=0, n=2, Literal(ScalarValue(utf8, \"a\")), Literal(ScalarValue(null, utf8)))), \"c\")])\n"
        "  Scan(path=\"t.parquet\", type=PARQUET, source_kind=COLUMNAR)\n"
    )
    _check(
        "SELECT NULL || s AS c FROM t",
        "Project(exprs=[Alias(When(WHEN BinaryOp(OR, UnaryOp(IS_NULL, Literal(ScalarValue(null, utf8))), UnaryOp(IS_NULL, ColRef(s))) THEN Literal(ScalarValue(null, utf8)), ELSE StringFnN(op=0, n=2, Literal(ScalarValue(null, utf8)), ColRef(s))), \"c\")])\n"
        "  Scan(path=\"t.parquet\", type=PARQUET, source_kind=COLUMNAR)\n"
    )
    _check(
        "SELECT NULL || NULL AS c FROM t",
        "Project(exprs=[Alias(When(WHEN BinaryOp(OR, UnaryOp(IS_NULL, Literal(ScalarValue(null, utf8))), UnaryOp(IS_NULL, Literal(ScalarValue(null, utf8)))) THEN Literal(ScalarValue(null, utf8)), ELSE StringFnN(op=0, n=2, Literal(ScalarValue(null, utf8)), Literal(ScalarValue(null, utf8)))), \"c\")])\n"
        "  Scan(path=\"t.parquet\", type=PARQUET, source_kind=COLUMNAR)\n"
    )
    # concat() keeps its own NULL-skipping node, with no CASE around it, and
    # is an operand of `||` like any string expression.
    _check(
        "SELECT concat(s, j) AS c FROM t",
        "Project(exprs=[Alias(StringFnN(op=0, n=2, ColRef(s), ColRef(j)), \"c\")])\n"
        "  Scan(path=\"t.parquet\", type=PARQUET, source_kind=COLUMNAR)\n"
    )
    _check(
        "SELECT concat(s, j) || s AS c FROM t",
        "Project(exprs=[Alias(When(WHEN BinaryOp(OR, UnaryOp(IS_NULL, StringFnN(op=0, n=2, ColRef(s), ColRef(j))), UnaryOp(IS_NULL, ColRef(s))) THEN Literal(ScalarValue(null, utf8)), ELSE StringFnN(op=0, n=2, StringFnN(op=0, n=2, ColRef(s), ColRef(j)), ColRef(s))), \"c\")])\n"
        "  Scan(path=\"t.parquet\", type=PARQUET, source_kind=COLUMNAR)\n"
    )
    _check(
        "SELECT k || NULL FROM t",
        "ERR: SQL not supported: the `||` operator over a non-STRING operand. DuckDB casts it to VARCHAR; this engine's concat takes STRING operands only, so cast it first with CAST(x AS VARCHAR)",
    )
    _check(
        "SELECT k || s FROM t",
        "ERR: SQL not supported: the `||` operator over a non-STRING operand. DuckDB casts it to VARCHAR; this engine's concat takes STRING operands only, so cast it first with CAST(x AS VARCHAR)",
    )
    _check(
        "SELECT s LIKE 'a%' AS l1, s NOT LIKE 'a%' AS l2, s ILIKE 'A%' AS l3 FROM t",
        "Project(exprs=[Alias(StringOp(LIKE, ColRef(s), \"a%\"), \"l1\"), Alias(UnaryOp(NOT, StringOp(LIKE, ColRef(s), \"a%\")), \"l2\"), Alias(StringOp(LIKE, StringFn(op=1, ColRef(s)), \"a%\"), \"l3\")])\n"
        "  Scan(path=\"t.parquet\", type=PARQUET, source_kind=COLUMNAR)\n"
    )
    _check(
        "SELECT k FROM t WHERE k > 1 AND v < 2 OR s = 'x'",
        "Project(exprs=[ColRef(k)])\n"
        "  Filter(predicate=BinaryOp(OR, BinaryOp(AND, BinaryOp(GT, ColRef(k), Literal(ScalarValue(int64, 1))), BinaryOp(LT, ColRef(v), Literal(ScalarValue(int64, 2)))), BinaryOp(EQ, ColRef(s), Literal(ScalarValue(utf8, \"x\")))))\n"
        "    Scan(path=\"t.parquet\", type=PARQUET, source_kind=COLUMNAR)\n"
    )


def test_unary_operators() raises:
    _check(
        "SELECT -k AS n, @k AS a, NOT b AS nb, k IS NULL AS isn, k IS NOT NULL AS inn FROM t",
        "Project(exprs=[Alias(UnaryOp(NEGATE, ColRef(k)), \"n\"), Alias(UnaryOp(ABS, ColRef(k)), \"a\"), Alias(UnaryOp(NOT, ColRef(b)), \"nb\"), Alias(UnaryOp(IS_NULL, ColRef(k)), \"isn\"), Alias(UnaryOp(IS_NOT_NULL, ColRef(k)), \"inn\")])\n"
        "  Scan(path=\"t.parquet\", type=PARQUET, source_kind=COLUMNAR)\n"
    )


def test_null_comparisons() raises:
    _check(
        "SELECT k FROM t WHERE k = NULL",
        "Project(exprs=[ColRef(k)])\n"
        "  Filter(predicate=BinaryOp(EQ, ColRef(k), Literal(ScalarValue(null, int64))))\n"
        "    Scan(path=\"t.parquet\", type=PARQUET, source_kind=COLUMNAR)\n"
    )
    _check(
        "SELECT k FROM t WHERE NULL = k",
        "Project(exprs=[ColRef(k)])\n"
        "  Filter(predicate=BinaryOp(EQ, ColRef(k), Literal(ScalarValue(null, int64))))\n"
        "    Scan(path=\"t.parquet\", type=PARQUET, source_kind=COLUMNAR)\n"
    )
    _check(
        "SELECT k FROM t WHERE k IN (1, NULL)",
        "Project(exprs=[ColRef(k)])\n"
        "  Filter(predicate=BinaryOp(OR, BinaryOp(EQ, ColRef(k), Literal(ScalarValue(int64, 1))), BinaryOp(EQ, ColRef(k), Literal(ScalarValue(null, int64)))))\n"
        "    Scan(path=\"t.parquet\", type=PARQUET, source_kind=COLUMNAR)\n"
    )
    _check(
        "SELECT NULL AS n FROM t",
        "ERR: SQL not supported: a NULL literal is served as a comparison operand (`x = NULL`, `x <> NULL`) and as an IN-list member (`x IN (1, NULL)`, `x NOT IN (1, NULL)`), as a CASE's `ELSE NULL`, as a CASE `THEN NULL` beside INT64 or FLOAT64 arms, and as a COALESCE / IFNULL argument beside a typed one; anywhere else (a projected NULL, `NOT NULL`, `NULL = NULL`, any other function argument, arithmetic, a CASE or COALESCE whose EVERY value is NULL) it needs a typed NULL value this engine's plan does not carry"
    )
    _check(
        "SELECT k FROM t WHERE NULL = NULL",
        "ERR: SQL not supported: a NULL literal is served as a comparison operand (`x = NULL`, `x <> NULL`) and as an IN-list member (`x IN (1, NULL)`, `x NOT IN (1, NULL)`), as a CASE's `ELSE NULL`, as a CASE `THEN NULL` beside INT64 or FLOAT64 arms, and as a COALESCE / IFNULL argument beside a typed one; anywhere else (a projected NULL, `NOT NULL`, `NULL = NULL`, any other function argument, arithmetic, a CASE or COALESCE whose EVERY value is NULL) it needs a typed NULL value this engine's plan does not carry"
    )


def _predicate_of(sql: String) raises -> String:
    """The text of the Filter predicate `_got` binds for `sql`."""
    var text = _got(sql)
    var key = String("Filter(predicate=")
    var at = text.find(key)
    assert_true(at >= 0, text)
    var rest = String(text[byte = at + key.byte_length():])
    var nl = rest.find("\n")
    return String(rest[byte = 0:nl - 1])


def test_boolean_tests() raises:
    _check(
        "SELECT b IS TRUE AS a, b IS FALSE AS c, b IS NOT TRUE AS d, b IS NOT FALSE AS e FROM t",
        "Project(exprs=[Alias(BinaryOp(AND, UnaryOp(IS_NOT_NULL, ColRef(b)), ColRef(b)), \"a\"), Alias(BinaryOp(AND, UnaryOp(IS_NOT_NULL, ColRef(b)), UnaryOp(NOT, ColRef(b))), \"c\"), Alias(BinaryOp(OR, UnaryOp(IS_NULL, ColRef(b)), UnaryOp(NOT, ColRef(b))), \"d\"), Alias(BinaryOp(OR, UnaryOp(IS_NULL, ColRef(b)), ColRef(b)), \"e\")])\n"
        "  Scan(path=\"t.parquet\", type=PARQUET, source_kind=COLUMNAR)\n"
    )
    # A comparison is a BOOLEAN operand; a boolean test is itself one.
    _check(
        "SELECT k FROM t WHERE k > 1 IS NOT TRUE",
        "Project(exprs=[ColRef(k)])\n"
        "  Filter(predicate=BinaryOp(OR, UnaryOp(IS_NULL, BinaryOp(GT, ColRef(k), Literal(ScalarValue(int64, 1)))), UnaryOp(NOT, BinaryOp(GT, ColRef(k), Literal(ScalarValue(int64, 1))))))\n"
        "    Scan(path=\"t.parquet\", type=PARQUET, source_kind=COLUMNAR)\n"
    )
    _check(
        "SELECT b IS TRUE IS NOT NULL AS x FROM t",
        "Project(exprs=[Alias(UnaryOp(IS_NOT_NULL, BinaryOp(AND, UnaryOp(IS_NOT_NULL, ColRef(b)), ColRef(b))), \"x\")])\n"
        "  Scan(path=\"t.parquet\", type=PARQUET, source_kind=COLUMNAR)\n"
    )
    # A NULL literal tests to a constant.
    _check(
        "SELECT NULL IS TRUE AS a, NULL IS FALSE AS b, NULL IS NOT TRUE AS c, NULL IS NOT FALSE AS d FROM t",
        "Project(exprs=[Alias(Literal(ScalarValue(bool, false)), \"a\"), Alias(Literal(ScalarValue(bool, false)), \"b\"), Alias(Literal(ScalarValue(bool, true)), \"c\"), Alias(Literal(ScalarValue(bool, true)), \"d\")])\n"
        "  Scan(path=\"t.parquet\", type=PARQUET, source_kind=COLUMNAR)\n"
    )
    var refusal = (
        "ERR: SQL not supported: `IS [NOT] TRUE` / `IS [NOT] FALSE` over an operand that"
        " is not a BOOLEAN. DuckDB casts the operand to BOOLEAN first (`1 IS TRUE`"
        " is true), and this engine has no cast to BOOLEAN, so only a BOOLEAN"
        " operand is served; a column of another type can be compared instead"
        " (`i <> 0`). An operand whose type is not known here, such as an"
        " outer-query column inside a subquery, is refused too."
    )
    _check("SELECT k IS TRUE FROM t", refusal)
    _check("SELECT s IS NOT FALSE FROM t", refusal)
    _check("SELECT k FROM t WHERE k + 1 IS NOT TRUE", refusal)


def test_is_distinct_from() raises:
    var same = "BinaryOp(OR, BinaryOp(AND, UnaryOp(IS_NULL, ColRef(k)), UnaryOp(IS_NULL, ColRef(g))), BinaryOp(AND, BinaryOp(AND, UnaryOp(IS_NOT_NULL, ColRef(k)), UnaryOp(IS_NOT_NULL, ColRef(g))), BinaryOp(EQ, ColRef(k), ColRef(g))))"
    _check(
        "SELECT k FROM t WHERE k IS NOT DISTINCT FROM g",
        "Project(exprs=[ColRef(k)])\n"
        "  Filter(predicate=" + same + ")\n"
        "    Scan(path=\"t.parquet\", type=PARQUET, source_kind=COLUMNAR)\n"
    )
    _check(
        "SELECT k FROM t WHERE k IS DISTINCT FROM g",
        "Project(exprs=[ColRef(k)])\n"
        "  Filter(predicate=UnaryOp(NOT, " + same + "))\n"
        "    Scan(path=\"t.parquet\", type=PARQUET, source_kind=COLUMNAR)\n"
    )
    # The comparison inside is the ordinary `=` for the operand types: an
    # INT32 column against an integer literal, a DECIMAL against a float.
    var i32_eq = _predicate_of("SELECT k FROM t WHERE i32 = 0")
    assert_true(i32_eq in _predicate_of("SELECT k FROM t WHERE i32 IS NOT DISTINCT FROM 0"))
    var dc_eq = _predicate_of("SELECT k FROM t WHERE dc = v")
    assert_true(dc_eq in _predicate_of("SELECT k FROM t WHERE dc IS DISTINCT FROM v"))
    var s_eq = _predicate_of("SELECT k FROM t WHERE s = 'x'")
    assert_true(s_eq in _predicate_of("SELECT k FROM t WHERE s IS DISTINCT FROM 'x'"))
    # A NULL literal on either side folds to the NULL test of the other side.
    _check(
        "SELECT k IS DISTINCT FROM NULL AS a, NULL IS DISTINCT FROM k AS b, k IS NOT DISTINCT FROM NULL AS c, NULL IS NOT DISTINCT FROM k AS d FROM t",
        "Project(exprs=[Alias(UnaryOp(IS_NOT_NULL, ColRef(k)), \"a\"), Alias(UnaryOp(IS_NOT_NULL, ColRef(k)), \"b\"), Alias(UnaryOp(IS_NULL, ColRef(k)), \"c\"), Alias(UnaryOp(IS_NULL, ColRef(k)), \"d\")])\n"
        "  Scan(path=\"t.parquet\", type=PARQUET, source_kind=COLUMNAR)\n"
    )
    _check(
        "SELECT NULL IS DISTINCT FROM NULL AS a, NULL IS NOT DISTINCT FROM NULL AS b FROM t",
        "Project(exprs=[Alias(Literal(ScalarValue(bool, false)), \"a\"), Alias(Literal(ScalarValue(bool, true)), \"b\")])\n"
        "  Scan(path=\"t.parquet\", type=PARQUET, source_kind=COLUMNAR)\n"
    )


def test_boolean_equality_binds_through_boolean_operators() raises:
    # Two boolean operands of = / <> bind as AND / OR / NOT; the plan has no
    # boolean column-vs-column comparison.
    var eq = "BinaryOp(OR, BinaryOp(AND, ColRef(b), ColRef(b)), BinaryOp(AND, UnaryOp(NOT, ColRef(b)), UnaryOp(NOT, ColRef(b))))"
    assert_equal(_predicate_of("SELECT k FROM t WHERE b = b"), eq)
    assert_equal(_predicate_of("SELECT k FROM t WHERE b <> b"), "UnaryOp(NOT, " + eq + ")")
    # IS NOT DISTINCT FROM over two booleans reaches the same `=`.
    assert_true(eq in _predicate_of("SELECT k FROM t WHERE b IS NOT DISTINCT FROM b"))
    # A boolean against a constant, and an ordered comparison, stay plain.
    assert_equal(
        _predicate_of("SELECT k FROM t WHERE b = TRUE"),
        "BinaryOp(EQ, ColRef(b), Literal(ScalarValue(bool, true)))",
    )
    assert_equal(
        _predicate_of("SELECT k FROM t WHERE b < b"), "BinaryOp(LT, ColRef(b), ColRef(b))"
    )


def test_integer_literal_past_bigint() raises:
    _check(
        "SELECT k FROM t WHERE u64 = 18446744073709551615",
        "Project(exprs=[ColRef(k)])\n"
        "  Filter(predicate=BinaryOp(EQ, ColRef(u64), Literal(ScalarValue(uint64, -1))))\n"
        "    Scan(path=\"t.parquet\", type=PARQUET, source_kind=COLUMNAR)\n"
    )
    _check(
        "SELECT k FROM t WHERE 18446744073709551615 = u64",
        "Project(exprs=[ColRef(k)])\n"
        "  Filter(predicate=BinaryOp(EQ, Literal(ScalarValue(uint64, -1)), ColRef(u64)))\n"
        "    Scan(path=\"t.parquet\", type=PARQUET, source_kind=COLUMNAR)\n"
    )
    _check(
        "SELECT k FROM t WHERE u64 = 18446744073709551616",
        "ERR: SQL not supported: the integer literal 18446744073709551616 is past BIGINT (9223372036854775807). DuckDB types it HUGEINT, a type this engine has no literal or column for; it is served only as one side of a comparison (= <> < <= > >=) against a plain column, when it fits UBIGINT (<= 18446744073709551615)."
    )
    _check(
        "SELECT 18446744073709551615 AS big FROM t",
        "ERR: SQL not supported: the integer literal 18446744073709551615 is past BIGINT (9223372036854775807). DuckDB types it HUGEINT, a type this engine has no literal or column for; it is served only as one side of a comparison (= <> < <= > >=) against a plain column, when it fits UBIGINT (<= 18446744073709551615)."
    )


def test_integer_cast_comparison_unwrap() raises:
    _check(
        "SELECT k FROM t WHERE CAST(k AS INTEGER) > 0",
        "Project(exprs=[ColRef(k)])\n"
        "  Filter(predicate=BinaryOp(GT, ColRef(k), Literal(ScalarValue(int64, 0))))\n"
        "    Scan(path=\"t.parquet\", type=PARQUET, source_kind=COLUMNAR)\n"
    )
    _check(
        "SELECT k FROM t WHERE 0 < CAST(k AS INTEGER)",
        "Project(exprs=[ColRef(k)])\n"
        "  Filter(predicate=BinaryOp(LT, Literal(ScalarValue(int64, 0)), ColRef(k)))\n"
        "    Scan(path=\"t.parquet\", type=PARQUET, source_kind=COLUMNAR)\n"
    )
    _check(
        "SELECT k FROM t WHERE CAST(k AS INTEGER) > 3000000000",
        "Project(exprs=[ColRef(k)])\n"
        "  Filter(predicate=BinaryOp(GT, Cast(Cast(ColRef(k), float64), int32), Literal(ScalarValue(int64, 3000000000))))\n"
        "    Scan(path=\"t.parquet\", type=PARQUET, source_kind=COLUMNAR)\n"
    )
    _check(
        "SELECT k FROM t WHERE CAST(CAST(k AS INTEGER) AS BIGINT) > 0",
        "Project(exprs=[ColRef(k)])\n"
        "  Filter(predicate=BinaryOp(GT, ColRef(k), Literal(ScalarValue(int64, 0))))\n"
        "    Scan(path=\"t.parquet\", type=PARQUET, source_kind=COLUMNAR)\n"
    )
    _check(
        "SELECT k FROM t WHERE CAST(k AS INTEGER) IN (5, 7)",
        "Project(exprs=[ColRef(k)])\n"
        "  Filter(predicate=BinaryOp(OR, BinaryOp(EQ, ColRef(k), Literal(ScalarValue(int64, 5))), BinaryOp(EQ, ColRef(k), Literal(ScalarValue(int64, 7)))))\n"
        "    Scan(path=\"t.parquet\", type=PARQUET, source_kind=COLUMNAR)\n"
    )
    _check(
        "SELECT k FROM t WHERE CAST(CAST(k AS INTEGER) AS BIGINT) IN (5, 7)",
        "Project(exprs=[ColRef(k)])\n"
        "  Filter(predicate=BinaryOp(OR, BinaryOp(EQ, Cast(Cast(Cast(ColRef(k), float64), int32), int64), Literal(ScalarValue(int64, 5))), BinaryOp(EQ, Cast(Cast(Cast(ColRef(k), float64), int32), int64), Literal(ScalarValue(int64, 7)))))\n"
        "    Scan(path=\"t.parquet\", type=PARQUET, source_kind=COLUMNAR)\n"
    )
    _check(
        "SELECT k FROM t WHERE CAST(k AS INTEGER) NOT IN (5, 7)",
        "Project(exprs=[ColRef(k)])\n"
        "  Filter(predicate=BinaryOp(AND, BinaryOp(NE, Cast(Cast(ColRef(k), float64), int32), Literal(ScalarValue(int64, 5))), BinaryOp(NE, Cast(Cast(ColRef(k), float64), int32), Literal(ScalarValue(int64, 7)))))\n"
        "    Scan(path=\"t.parquet\", type=PARQUET, source_kind=COLUMNAR)\n"
    )
    _check(
        "SELECT k FROM t WHERE CAST(k AS SMALLINT) > 40000",
        "ERR: SQL not supported: CAST to SMALLINT. This engine converts to INTEGER / BIGINT / REAL / DOUBLE — the four targets its cast kernels reach from every numeric source — and refuses every other target BY NAME rather than approximating it with the nearest one: a CAST that answered a number of the wrong type would be a wrong answer with a success code."
    )
    _check(
        "SELECT k FROM t WHERE CAST(k AS TINYINT) > 5",
        "Project(exprs=[ColRef(k)])\n"
        "  Filter(predicate=BinaryOp(GT, ColRef(k), Literal(ScalarValue(int64, 5))))\n"
        "    Scan(path=\"t.parquet\", type=PARQUET, source_kind=COLUMNAR)\n"
    )
    _check(
        "SELECT k FROM t WHERE CAST(v AS INTEGER) > 0",
        "Project(exprs=[ColRef(k)])\n"
        "  Filter(predicate=BinaryOp(GT, Cast(ColRef(v), int32), Literal(ScalarValue(int64, 0))))\n"
        "    Scan(path=\"t.parquet\", type=PARQUET, source_kind=COLUMNAR)\n"
    )


def test_integer_cast_constant_moves() raises:
    _check(
        "SELECT k FROM t WHERE CAST(k AS INTEGER) + 1 > 0",
        "Project(exprs=[ColRef(k)])\n"
        "  Filter(predicate=BinaryOp(GT, ColRef(k), Literal(ScalarValue(int64, -1))))\n"
        "    Scan(path=\"t.parquet\", type=PARQUET, source_kind=COLUMNAR)\n"
    )
    _check(
        "SELECT k FROM t WHERE CAST(k AS INTEGER) - 1 > 0",
        "Project(exprs=[ColRef(k)])\n"
        "  Filter(predicate=BinaryOp(GT, ColRef(k), Literal(ScalarValue(int64, 1))))\n"
        "    Scan(path=\"t.parquet\", type=PARQUET, source_kind=COLUMNAR)\n"
    )
    _check(
        "SELECT k FROM t WHERE 1 + CAST(k AS INTEGER) > 0",
        "Project(exprs=[ColRef(k)])\n"
        "  Filter(predicate=BinaryOp(GT, ColRef(k), Literal(ScalarValue(int64, -1))))\n"
        "    Scan(path=\"t.parquet\", type=PARQUET, source_kind=COLUMNAR)\n"
    )
    _check(
        "SELECT k FROM t WHERE 0 < CAST(k AS INTEGER) + 1",
        "Project(exprs=[ColRef(k)])\n"
        "  Filter(predicate=BinaryOp(LT, Literal(ScalarValue(int64, -1)), ColRef(k)))\n"
        "    Scan(path=\"t.parquet\", type=PARQUET, source_kind=COLUMNAR)\n"
    )
    _check(
        "SELECT k FROM t WHERE CAST(k AS INTEGER) + 1 IN (6, 7)",
        "Project(exprs=[ColRef(k)])\n"
        "  Filter(predicate=BinaryOp(OR, BinaryOp(EQ, BinaryOp(ADD, Cast(Cast(ColRef(k), float64), int32), Literal(ScalarValue(int64, 1))), Literal(ScalarValue(int64, 6))), BinaryOp(EQ, BinaryOp(ADD, Cast(Cast(ColRef(k), float64), int32), Literal(ScalarValue(int64, 1))), Literal(ScalarValue(int64, 7)))))\n"
        "    Scan(path=\"t.parquet\", type=PARQUET, source_kind=COLUMNAR)\n"
    )
    _check(
        "SELECT k FROM t WHERE CAST(k AS INTEGER) + 9223372036854775807 > -10",
        "Project(exprs=[ColRef(k)])\n"
        "  Filter(predicate=BinaryOp(GT, BinaryOp(ADD, Cast(Cast(ColRef(k), float64), int32), Literal(ScalarValue(int64, 9223372036854775807))), Literal(ScalarValue(int64, -10))))\n"
        "    Scan(path=\"t.parquet\", type=PARQUET, source_kind=COLUMNAR)\n"
    )


def test_literals_and_dates() raises:
    _check(
        "SELECT 'abc' AS s1, 1.5 AS f1, true AS t1, false AS f2 FROM t",
        "Project(exprs=[Alias(Literal(ScalarValue(utf8, \"abc\")), \"s1\"), Alias(Literal(ScalarValue(float64, 1.5)), \"f1\"), Alias(Literal(ScalarValue(bool, true)), \"t1\"), Alias(Literal(ScalarValue(bool, false)), \"f2\")])\n"
        "  Scan(path=\"t.parquet\", type=PARQUET, source_kind=COLUMNAR)\n"
    )
    _check(
        "SELECT k FROM t WHERE true",
        "Project(exprs=[ColRef(k)])\n"
        "  Filter(predicate=Literal(ScalarValue(bool, true)))\n"
        "    Scan(path=\"t.parquet\", type=PARQUET, source_kind=COLUMNAR)\n"
    )
    _check(
        "SELECT k FROM t WHERE d = DATE '2021-02-28'",
        "Project(exprs=[ColRef(k)])\n"
        "  Filter(predicate=BinaryOp(EQ, ColRef(d), Literal(ScalarValue(date32, 18686))))\n"
        "    Scan(path=\"t.parquet\", type=PARQUET, source_kind=COLUMNAR)\n"
    )
    _check(
        "SELECT k FROM t WHERE d = DATE '2021-02-30'",
        "ERR: SQL bind error: date out of range '2021-02-30'"
    )
    _check(
        "SELECT k FROM t WHERE d = DATE '2020-02-29'",
        "Project(exprs=[ColRef(k)])\n"
        "  Filter(predicate=BinaryOp(EQ, ColRef(d), Literal(ScalarValue(date32, 18321))))\n"
        "    Scan(path=\"t.parquet\", type=PARQUET, source_kind=COLUMNAR)\n"
    )
    _check(
        "SELECT k FROM t WHERE d = DATE '2021-13-01'",
        "ERR: SQL bind error: date out of range '2021-13-01'"
    )
    _check(
        "SELECT k FROM t WHERE d = DATE '21-01-01'",
        "ERR: SQL bind error: malformed date literal '21-01-01' (want YYYY-MM-DD)"
    )
    _check(
        "SELECT k FROM t WHERE d = DATE '1900-02-29'",
        "ERR: SQL bind error: date out of range '1900-02-29'"
    )
    _check(
        "SELECT k FROM t WHERE d = DATE '2000-02-29'",
        "Project(exprs=[ColRef(k)])\n"
        "  Filter(predicate=BinaryOp(EQ, ColRef(d), Literal(ScalarValue(date32, 11016))))\n"
        "    Scan(path=\"t.parquet\", type=PARQUET, source_kind=COLUMNAR)\n"
    )
    _check(
        "SELECT k FROM t WHERE d = DATE '2021-04-31'",
        "ERR: SQL bind error: date out of range '2021-04-31'"
    )


def test_case_typing() raises:
    _check(
        "SELECT CASE WHEN k > 1 THEN v ELSE 0 END AS c1 FROM t",
        "Project(exprs=[Alias(When(WHEN BinaryOp(GT, ColRef(k), Literal(ScalarValue(int64, 1))) THEN ColRef(v), ELSE Literal(ScalarValue(float64, 0.0))), \"c1\")])\n"
        "  Scan(path=\"t.parquet\", type=PARQUET, source_kind=COLUMNAR)\n"
    )
    _check(
        "SELECT CASE WHEN k > 1 THEN 1 END AS c2 FROM t",
        "Project(exprs=[Alias(When(WHEN BinaryOp(GT, ColRef(k), Literal(ScalarValue(int64, 1))) THEN Literal(ScalarValue(int64, 1)), ELSE Literal(ScalarValue(null, int64))), \"c2\")])\n"
        "  Scan(path=\"t.parquet\", type=PARQUET, source_kind=COLUMNAR)\n"
    )
    _check(
        "SELECT CASE WHEN k > 1 THEN NULL ELSE 2 END AS c3 FROM t",
        "Project(exprs=[Alias(When(WHEN BinaryOp(GT, ColRef(k), Literal(ScalarValue(int64, 1))) THEN Literal(ScalarValue(null, int64)), ELSE Literal(ScalarValue(int64, 2))), \"c3\")])\n"
        "  Scan(path=\"t.parquet\", type=PARQUET, source_kind=COLUMNAR)\n"
    )
    _check(
        "SELECT CASE WHEN k > 1 THEN NULL ELSE 2.5 END AS c4 FROM t",
        "Project(exprs=[Alias(When(WHEN BinaryOp(GT, ColRef(k), Literal(ScalarValue(int64, 1))) THEN Literal(ScalarValue(null, float64)), ELSE Literal(ScalarValue(float64, 2.5))), \"c4\")])\n"
        "  Scan(path=\"t.parquet\", type=PARQUET, source_kind=COLUMNAR)\n"
    )
    _check(
        "SELECT CASE WHEN k > 1 THEN NULL ELSE s END AS c5 FROM t",
        "ERR: SQL not supported: a CASE arm `THEN NULL` beside arms that are neither INT64 nor FLOAT64 (a string, a date, a boolean or a narrower integer). DuckDB types the NULL as its sibling arms; the typed NULL values this engine's plan can carry are INT64 and FLOAT64 only, and every CASE arm must share one type. A NULL beside INT64 or FLOAT64 arms is served; so is an omitted ELSE."
    )
    _check(
        "SELECT CASE WHEN k > 1 THEN NULL ELSE NULL END AS c6 FROM t",
        "ERR: SQL not supported: a NULL literal is served as a comparison operand (`x = NULL`, `x <> NULL`) and as an IN-list member (`x IN (1, NULL)`, `x NOT IN (1, NULL)`), as a CASE's `ELSE NULL`, as a CASE `THEN NULL` beside INT64 or FLOAT64 arms, and as a COALESCE / IFNULL argument beside a typed one; anywhere else (a projected NULL, `NOT NULL`, `NULL = NULL`, any other function argument, arithmetic, a CASE or COALESCE whose EVERY value is NULL) it needs a typed NULL value this engine's plan does not carry"
    )
    _check(
        "SELECT CASE WHEN k > 1 THEN 1 ELSE NULL END AS c7 FROM t",
        "Project(exprs=[Alias(When(WHEN BinaryOp(GT, ColRef(k), Literal(ScalarValue(int64, 1))) THEN Literal(ScalarValue(int64, 1)), ELSE Literal(ScalarValue(null, int64))), \"c7\")])\n"
        "  Scan(path=\"t.parquet\", type=PARQUET, source_kind=COLUMNAR)\n"
    )
    _check(
        "SELECT CASE k WHEN 1 THEN 'a' ELSE 'b' END AS c8 FROM t",
        "Project(exprs=[Alias(When(WHEN BinaryOp(EQ, ColRef(k), Literal(ScalarValue(int64, 1))) THEN Literal(ScalarValue(utf8, \"a\")), ELSE Literal(ScalarValue(utf8, \"b\"))), \"c8\")])\n"
        "  Scan(path=\"t.parquet\", type=PARQUET, source_kind=COLUMNAR)\n"
    )


def test_case_without_else_over_non_numeric_arms() raises:
    _check(
        "SELECT CASE WHEN k > 1 THEN s END AS c FROM t",
        "ERR: SQL not supported: a CASE with no ELSE whose THEN arms are neither INT64 nor FLOAT64 (a string, a date, a boolean or a narrower integer). The omitted ELSE is a NULL of the arms' type, the typed NULL values this engine's plan can carry are INT64 and FLOAT64 only, and every CASE arm must share one type. Write an explicit ELSE of the same type."
    )
    _check(
        "SELECT CASE WHEN k > 1 THEN i32 END AS c FROM t",
        "ERR: SQL not supported: a CASE with no ELSE whose THEN arms are neither INT64 nor FLOAT64 (a string, a date, a boolean or a narrower integer). The omitted ELSE is a NULL of the arms' type, the typed NULL values this engine's plan can carry are INT64 and FLOAT64 only, and every CASE arm must share one type. Write an explicit ELSE of the same type."
    )
    _check(
        "SELECT CASE WHEN k > 1 THEN d END AS c FROM t",
        "ERR: SQL not supported: a CASE with no ELSE whose THEN arms are neither INT64 nor FLOAT64 (a string, a date, a boolean or a narrower integer). The omitted ELSE is a NULL of the arms' type, the typed NULL values this engine's plan can carry are INT64 and FLOAT64 only, and every CASE arm must share one type. Write an explicit ELSE of the same type."
    )
    _check(
        "SELECT CASE WHEN k > 1 THEN 1 WHEN k > 2 THEN i32 END AS c FROM t",
        "ERR: SQL not supported: a CASE with no ELSE whose THEN arms are neither INT64 nor FLOAT64 (a string, a date, a boolean or a narrower integer). The omitted ELSE is a NULL of the arms' type, the typed NULL values this engine's plan can carry are INT64 and FLOAT64 only, and every CASE arm must share one type. Write an explicit ELSE of the same type."
    )


def _case_proj(item: String) -> String:
    return (
        "Project(exprs=[" + item + "])\n"
        "  Scan(path=\"t.parquet\", type=PARQUET, source_kind=COLUMNAR)\n"
    )


def _c64(col: String) -> String:
    return "Cast(ColRef(" + col + "), int64)"


def _gt(col: String, v: String) -> String:
    return "BinaryOp(GT, ColRef(" + col + "), Literal(ScalarValue(int64, " + v + ")))"


def test_case_over_mixed_integer_widths() raises:
    # INT8 and INT64 arms: both share INT64, the CASE is BIGINT (no cast back).
    _check(
        "SELECT CASE WHEN i64 > 1 THEN i8 ELSE i64 END AS c FROM iw",
        _case_proj(
            "Alias(When(WHEN " + _gt("i64", "1") + " THEN " + _c64("i8")
            + ", ELSE ColRef(i64)), \"c\")"
        ),
    )
    # INT16 and INT32 arms: INTEGER, the CASE is cast back to INT32.
    _check(
        "SELECT CASE WHEN i64 > 1 THEN i16 ELSE i32 END AS c FROM iw",
        _case_proj(
            "Alias(Cast(When(WHEN " + _gt("i64", "1") + " THEN " + _c64("i16")
            + ", ELSE " + _c64("i32") + "), int32), \"c\")"
        ),
    )
    # Several arms and a literal ELSE that fits INTEGER; an INT64 arm with a
    # literal ELSE; a THEN NULL arm beside INT64 arms.
    _check(
        "SELECT CASE WHEN i64 > 1 THEN i32 WHEN i64 > 2 THEN u8 ELSE -1 END AS c FROM iw",
        _case_proj(
            "Alias(Cast(When(WHEN " + _gt("i64", "1") + " THEN " + _c64("i32")
            + ", WHEN " + _gt("i64", "2") + " THEN " + _c64("u8")
            + ", ELSE Literal(ScalarValue(int64, -1))), int32), \"c\")"
        ),
    )
    _check(
        "SELECT CASE WHEN i64 > 1 THEN i8 WHEN i64 > 2 THEN i64 ELSE 5 END AS c FROM iw",
        _case_proj(
            "Alias(When(WHEN " + _gt("i64", "1") + " THEN " + _c64("i8")
            + ", WHEN " + _gt("i64", "2") + " THEN ColRef(i64)"
            + ", ELSE Literal(ScalarValue(int64, 5))), \"c\")"
        ),
    )
    _check(
        "SELECT CASE WHEN i64 > 1 THEN NULL ELSE i64 END AS c FROM iw",
        _case_proj(
            "Alias(When(WHEN " + _gt("i64", "1")
            + " THEN Literal(ScalarValue(null, int64)), ELSE ColRef(i64)), \"c\")"
        ),
    )
    # A NULL arm or an omitted ELSE beside a narrower integer stays refused.
    _check(
        "SELECT CASE WHEN i64 > 1 THEN NULL ELSE i32 END AS c FROM iw",
        "ERR: SQL not supported: a CASE arm `THEN NULL` beside arms that are neither INT64 nor FLOAT64 (a string, a date, a boolean or a narrower integer). DuckDB types the NULL as its sibling arms; the typed NULL values this engine's plan can carry are INT64 and FLOAT64 only, and every CASE arm must share one type. A NULL beside INT64 or FLOAT64 arms is served; so is an omitted ELSE.",
    )
    _check(
        "SELECT CASE WHEN i64 > 1 THEN i8 WHEN i64 > 2 THEN i64 END AS c FROM iw",
        "ERR: SQL not supported: a CASE with no ELSE whose THEN arms are neither INT64 nor FLOAT64 (a string, a date, a boolean or a narrower integer). The omitted ELSE is a NULL of the arms' type, the typed NULL values this engine's plan can carry are INT64 and FLOAT64 only, and every CASE arm must share one type. Write an explicit ELSE of the same type.",
    )


def _iw_schema() raises -> Schema:
    var sb = SchemaBuilder()
    sb.add_field(Field(String("i8"), ArrowType.INT8, True))
    sb.add_field(Field(String("u64"), ArrowType.UINT64, True))
    return sb.build()


def test_unify_integer_arms_directly() raises:
    var sch = _iw_schema()
    var null64 = Expr.literal(ScalarValue.null(DType.int64))
    var narrow = False
    # A NULL arm adds no type: INT8 beside it stays TINYINT, a type the CASE
    # cannot produce, so the unification refuses it by name.
    var a = List[Expr]()
    a.append(Expr.col_ref("i8"))
    a.append(null64.copy())
    var refused = String("")
    try:
        _ = _unify_integer_arms(a^, sch, narrow)
    except e:
        refused = String(e)
    assert_equal(
        refused,
        "SQL not supported: a CASE, coalesce, ifnull, nullif, greatest or least whose integer arms have the common type TINYINT in DuckDB. This engine computes such a CASE in BIGINT and casts an answer back to INTEGER only, so the result would have another type than DuckDB's. CAST an argument to INTEGER or BIGINT to pick the result type.",
    )
    # A column the schema lacks, and a UINT64 column, leave the arms as given.
    var b = List[Expr]()
    b.append(Expr.col_ref("i8"))
    b.append(Expr.col_ref("zz"))
    narrow = True
    var ub = _unify_integer_arms(b^, sch, narrow)
    assert_equal(String(ub[0]), "ColRef(i8)")
    assert_false(narrow)
    var c = List[Expr]()
    c.append(Expr.col_ref("i8"))
    c.append(Expr.col_ref("u64"))
    narrow = True
    var uc = _unify_integer_arms(c^, sch, narrow)
    assert_equal(String(uc[0]), "ColRef(i8)")
    assert_false(narrow)
    # Literals and NULLs alone are not touched.
    var d = List[Expr]()
    d.append(Expr.literal(ScalarValue.from_int64(1)))
    d.append(null64.copy())
    narrow = True
    var ud = _unify_integer_arms(d^, sch, narrow)
    assert_equal(String(ud[0]), "Literal(ScalarValue(int64, 1))")
    assert_false(narrow)


def test_scalar_position_refusals() raises:
    _check(
        "SELECT rank() OVER (ORDER BY k) + 1 FROM t",
        "ERR: SQL not supported: a window function `f(...) OVER (...)` in this position (a window function may stand only in the SELECT list and in ORDER BY)"
    )
    _check(
        "SELECT sum(k) FROM t WHERE sum(k) > 1",
        "ERR: SQL bind error: aggregate function not allowed in this position"
    )


def test_case_typing_of_more_arm_shapes() raises:
    _check(
        "SELECT CASE WHEN k > 1 THEN v END AS c FROM t",
        "Project(exprs=[Alias(When(WHEN BinaryOp(GT, ColRef(k), Literal(ScalarValue(int64, 1))) THEN ColRef(v), ELSE Literal(ScalarValue(null, float64))), \"c\")])\n"
        "  Scan(path=\"t.parquet\", type=PARQUET, source_kind=COLUMNAR)\n"
    )
    _check(
        "SELECT CASE WHEN k > 1 THEN NULL WHEN k > 2 THEN 5 ELSE 6 END AS c FROM t",
        "Project(exprs=[Alias(When(WHEN BinaryOp(GT, ColRef(k), Literal(ScalarValue(int64, 1))) THEN Literal(ScalarValue(null, int64)), WHEN BinaryOp(GT, ColRef(k), Literal(ScalarValue(int64, 2))) THEN Literal(ScalarValue(int64, 5)), ELSE Literal(ScalarValue(int64, 6))), \"c\")])\n"
        "  Scan(path=\"t.parquet\", type=PARQUET, source_kind=COLUMNAR)\n"
    )
    _check(
        "SELECT CASE WHEN k > 1 THEN NULL WHEN k > 2 THEN 5.5 ELSE 6 END AS c FROM t",
        "Project(exprs=[Alias(When(WHEN BinaryOp(GT, ColRef(k), Literal(ScalarValue(int64, 1))) THEN Literal(ScalarValue(null, float64)), WHEN BinaryOp(GT, ColRef(k), Literal(ScalarValue(int64, 2))) THEN Literal(ScalarValue(float64, 5.5)), ELSE Literal(ScalarValue(float64, 6.0))), \"c\")])\n"
        "  Scan(path=\"t.parquet\", type=PARQUET, source_kind=COLUMNAR)\n"
    )
    _check(
        "SELECT CASE WHEN k > 1 THEN NULL WHEN k > 2 THEN k + 1 END AS c FROM t",
        "Project(exprs=[Alias(When(WHEN BinaryOp(GT, ColRef(k), Literal(ScalarValue(int64, 1))) THEN Literal(ScalarValue(null, int64)), WHEN BinaryOp(GT, ColRef(k), Literal(ScalarValue(int64, 2))) THEN BinaryOp(ADD, ColRef(k), Literal(ScalarValue(int64, 1))), ELSE Literal(ScalarValue(null, int64))), \"c\")])\n"
        "  Scan(path=\"t.parquet\", type=PARQUET, source_kind=COLUMNAR)\n"
    )
    _check(
        "SELECT CASE WHEN k > 1 THEN k + v ELSE 0 END AS c FROM t",
        "Project(exprs=[Alias(When(WHEN BinaryOp(GT, ColRef(k), Literal(ScalarValue(int64, 1))) THEN BinaryOp(ADD, ColRef(k), ColRef(v)), ELSE Literal(ScalarValue(float64, 0.0))), \"c\")])\n"
        "  Scan(path=\"t.parquet\", type=PARQUET, source_kind=COLUMNAR)\n"
    )
    _check(
        "SELECT CASE WHEN k > 1 THEN CAST(k AS DOUBLE) ELSE 0 END AS c FROM t",
        "Project(exprs=[Alias(When(WHEN BinaryOp(GT, ColRef(k), Literal(ScalarValue(int64, 1))) THEN Cast(ColRef(k), float64), ELSE Literal(ScalarValue(float64, 0.0))), \"c\")])\n"
        "  Scan(path=\"t.parquet\", type=PARQUET, source_kind=COLUMNAR)\n"
    )
    _check(
        "SELECT CASE WHEN k > 1 THEN NULL ELSE i32 END AS c FROM t",
        "ERR: SQL not supported: a CASE arm `THEN NULL` beside arms that are neither INT64 nor FLOAT64 (a string, a date, a boolean or a narrower integer). DuckDB types the NULL as its sibling arms; the typed NULL values this engine's plan can carry are INT64 and FLOAT64 only, and every CASE arm must share one type. A NULL beside INT64 or FLOAT64 arms is served; so is an omitted ELSE."
    )
    _check(
        "SELECT coalesce(k + v, 0) AS c FROM t",
        "Project(exprs=[Alias(When(WHEN UnaryOp(IS_NOT_NULL, BinaryOp(ADD, ColRef(k), ColRef(v))) THEN BinaryOp(ADD, ColRef(k), ColRef(v)), ELSE Literal(ScalarValue(float64, 0.0))), \"c\")])\n"
        "  Scan(path=\"t.parquet\", type=PARQUET, source_kind=COLUMNAR)\n"
    )


def test_integer_cast_unwrap_declines() raises:
    _check(
        "SELECT k FROM t WHERE CAST(k AS INTEGER) > 1.5",
        "Project(exprs=[ColRef(k)])\n"
        "  Filter(predicate=BinaryOp(GT, Cast(Cast(ColRef(k), float64), int32), Literal(ScalarValue(float64, 1.5))))\n"
        "    Scan(path=\"t.parquet\", type=PARQUET, source_kind=COLUMNAR)\n"
    )
    _check(
        "SELECT k FROM t WHERE CAST(k AS DOUBLE) > 1",
        "Project(exprs=[ColRef(k)])\n"
        "  Filter(predicate=BinaryOp(GT, Cast(ColRef(k), float64), Literal(ScalarValue(int64, 1))))\n"
        "    Scan(path=\"t.parquet\", type=PARQUET, source_kind=COLUMNAR)\n"
    )
    _check(
        "SELECT k FROM t WHERE CAST(k + 1 AS INTEGER) > 0",
        "Project(exprs=[ColRef(k)])\n"
        "  Filter(predicate=BinaryOp(GT, Cast(Cast(BinaryOp(ADD, ColRef(k), Literal(ScalarValue(int64, 1))), float64), int32), Literal(ScalarValue(int64, 0))))\n"
        "    Scan(path=\"t.parquet\", type=PARQUET, source_kind=COLUMNAR)\n"
    )
    _check(
        "SELECT k FROM t WHERE CAST(s AS INTEGER) > 0",
        "ERR: SQL not supported: CAST from a STRING to INTEGER. What is refused is the ROUNDING: DuckDB v1.5.3 answers 4 for CAST('3.5' AS BIGINT) and 3 for CAST('2.5' AS BIGINT), rounding half AWAY FROM ZERO — a third model, different again from the half-to-even it uses for CAST(<double> AS BIGINT) — and `cast_string_to_int64` in kernels parses an integer spelling only, so serving this would raise where DuckDB answers a number. Convert in your application, or cast a numeric column instead."
    )
    _check(
        "SELECT k FROM t WHERE CAST(k AS INTEGER) * 2 > 0",
        "Project(exprs=[ColRef(k)])\n"
        "  Filter(predicate=BinaryOp(GT, BinaryOp(MUL, Cast(Cast(ColRef(k), float64), int32), Literal(ScalarValue(int64, 2))), Literal(ScalarValue(int64, 0))))\n"
        "    Scan(path=\"t.parquet\", type=PARQUET, source_kind=COLUMNAR)\n"
    )
    _check(
        "SELECT k FROM t WHERE k + 1 > 0",
        "Project(exprs=[ColRef(k)])\n"
        "  Filter(predicate=BinaryOp(GT, BinaryOp(ADD, ColRef(k), Literal(ScalarValue(int64, 1))), Literal(ScalarValue(int64, 0))))\n"
        "    Scan(path=\"t.parquet\", type=PARQUET, source_kind=COLUMNAR)\n"
    )
    _check(
        "SELECT k FROM t WHERE 5 - CAST(k AS INTEGER) > 0",
        "Project(exprs=[ColRef(k)])\n"
        "  Filter(predicate=BinaryOp(GT, BinaryOp(SUB, Literal(ScalarValue(int64, 5)), Cast(Cast(ColRef(k), float64), int32)), Literal(ScalarValue(int64, 0))))\n"
        "    Scan(path=\"t.parquet\", type=PARQUET, source_kind=COLUMNAR)\n"
    )
    _check(
        "SELECT k FROM t WHERE CAST(k AS INTEGER) + 1 > 18446744073709551615",
        "ERR: SQL not supported: the integer literal 18446744073709551615 is past BIGINT (9223372036854775807). DuckDB types it HUGEINT, a type this engine has no literal or column for; it is served only as one side of a comparison (= <> < <= > >=) against a plain column, when it fits UBIGINT (<= 18446744073709551615)."
    )
    _check(
        "SELECT k FROM t WHERE CAST(k AS INTEGER) + 18446744073709551615 > 0",
        "ERR: SQL not supported: the integer literal 18446744073709551615 is past BIGINT (9223372036854775807). DuckDB types it HUGEINT, a type this engine has no literal or column for; it is served only as one side of a comparison (= <> < <= > >=) against a plain column, when it fits UBIGINT (<= 18446744073709551615)."
    )
    _check(
        "SELECT k FROM t WHERE CAST(k AS INTEGER) + 1 > 3000000000",
        "Project(exprs=[ColRef(k)])\n"
        "  Filter(predicate=BinaryOp(GT, BinaryOp(ADD, Cast(Cast(ColRef(k), float64), int32), Literal(ScalarValue(int64, 1))), Literal(ScalarValue(int64, 3000000000))))\n"
        "    Scan(path=\"t.parquet\", type=PARQUET, source_kind=COLUMNAR)\n"
    )
    _check(
        "SELECT k FROM t WHERE CAST(k AS INTEGER) + 2 > -9223372036854775807",
        "Project(exprs=[ColRef(k)])\n"
        "  Filter(predicate=BinaryOp(GT, BinaryOp(ADD, Cast(Cast(ColRef(k), float64), int32), Literal(ScalarValue(int64, 2))), Literal(ScalarValue(int64, -9223372036854775807))))\n"
        "    Scan(path=\"t.parquet\", type=PARQUET, source_kind=COLUMNAR)\n"
    )
    _check(
        "SELECT k FROM t WHERE CAST(k AS INTEGER) + -2 > 9223372036854775807",
        "Project(exprs=[ColRef(k)])\n"
        "  Filter(predicate=BinaryOp(GT, BinaryOp(ADD, Cast(Cast(ColRef(k), float64), int32), Literal(ScalarValue(int64, -2))), Literal(ScalarValue(int64, 9223372036854775807))))\n"
        "    Scan(path=\"t.parquet\", type=PARQUET, source_kind=COLUMNAR)\n"
    )
    _check(
        "SELECT k FROM t WHERE CAST(k AS INTEGER) - 2 > 9223372036854775807",
        "Project(exprs=[ColRef(k)])\n"
        "  Filter(predicate=BinaryOp(GT, BinaryOp(SUB, Cast(Cast(ColRef(k), float64), int32), Literal(ScalarValue(int64, 2))), Literal(ScalarValue(int64, 9223372036854775807))))\n"
        "    Scan(path=\"t.parquet\", type=PARQUET, source_kind=COLUMNAR)\n"
    )
    _check(
        "SELECT k FROM t WHERE CAST(k AS INTEGER) - -2 > -9223372036854775807",
        "Project(exprs=[ColRef(k)])\n"
        "  Filter(predicate=BinaryOp(GT, BinaryOp(SUB, Cast(Cast(ColRef(k), float64), int32), Literal(ScalarValue(int64, -2))), Literal(ScalarValue(int64, -9223372036854775807))))\n"
        "    Scan(path=\"t.parquet\", type=PARQUET, source_kind=COLUMNAR)\n"
    )
    _check(
        "SELECT k FROM t WHERE CAST(k AS INTEGER) = 1 AND CAST(k AS BIGINT) <> 2 AND CAST(k AS INTEGER) <= 3 AND CAST(k AS INTEGER) >= 0 AND CAST(k AS INTEGER) < 9",
        "Project(exprs=[ColRef(k)])\n"
        "  Filter(predicate=BinaryOp(AND, BinaryOp(AND, BinaryOp(AND, BinaryOp(AND, BinaryOp(EQ, ColRef(k), Literal(ScalarValue(int64, 1))), BinaryOp(NE, ColRef(k), Literal(ScalarValue(int64, 2)))), BinaryOp(LE, ColRef(k), Literal(ScalarValue(int64, 3)))), BinaryOp(GE, ColRef(k), Literal(ScalarValue(int64, 0)))), BinaryOp(LT, ColRef(k), Literal(ScalarValue(int64, 9)))))\n"
        "    Scan(path=\"t.parquet\", type=PARQUET, source_kind=COLUMNAR)\n"
    )
    _check(
        "SELECT k FROM t WHERE k BETWEEN 1 AND 3",
        "Project(exprs=[ColRef(k)])\n"
        "  Filter(predicate=BinaryOp(AND, BinaryOp(GE, ColRef(k), Literal(ScalarValue(int64, 1))), BinaryOp(LE, ColRef(k), Literal(ScalarValue(int64, 3)))))\n"
        "    Scan(path=\"t.parquet\", type=PARQUET, source_kind=COLUMNAR)\n"
    )


def main() raises:
    TestSuite.discover_tests[__functions_in_module()]().run()
