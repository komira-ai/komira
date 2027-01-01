# =============================================================================
# test_filter_string_fn_n_null_scope: the `EXPR_STRING_FN_N` arm of the
# NULL-collapse walk (`predicate_null_scope._collect_predicate_col_refs`)
# =============================================================================
#
# What these tests hold:
#
#   * `strptime(s, fmt) < TIMESTAMP '...'` is served, and keeps exactly the
#     rows whose parsed value is less: a NULL `s` is UNKNOWN and dropped, and a
#     NULL in a column the predicate does not read drops nothing.
#   * Under `NOT (...)` the UNKNOWN rows stay out: a NULL `s` is not collapsed
#     to FALSE inside the NOT.
#   * `try_strptime` drops the rows that do not parse as UNKNOWN too, under the
#     comparison and under its NOT; strict `strptime` raises DuckDB's error on
#     such a row instead of dropping it.
#   * `concat` names no input column (it is never NULL), so a NULL argument
#     does not drop a row `concat` still answers; `concat_ws` names only its
#     separator's columns, so a NULL value is skipped and a NULL separator is
#     UNKNOWN, and a `concat_ws` node with no argument names none.
#   * For every declared n-ary op, the validity the walk derives equals the
#     validity of the column the evaluator produces, row for row, and the list
#     of ops the test covers is every op `string_fn_n_arity` declares.
#   * An op with no declared rule is refused by name, with the full sentence.
#
# The NULL rows of every text column store a value that parses or matches, so
# a build that reads the data under a NULL row instead of its validity keeps
# the row and is caught.
# =============================================================================

from std.testing import TestSuite, assert_equal, assert_true

from arrow.arrow_types import ArrowType
from arrow.column import Column
from arrow.primitive_array import PrimitiveArray
from arrow.schema import (
    Field,
    RecordBatch,
    RecordBatchBuilder,
    SchemaBuilder,
)
from arrow.string_array import StringArray
from plan_expr.expr import (
    BIN_EQ,
    BIN_LT,
    EXPR_STRING_FN_N,
    Expr,
    STRFNN_CONCAT,
    STRFNN_CONCAT_WS,
    STRFNN_DAMERAU_LEVENSHTEIN,
    STRFNN_HAMMING,
    STRFNN_JACCARD,
    STRFNN_JARO,
    STRFNN_JARO_WINKLER,
    STRFNN_LEVENSHTEIN,
    STRFNN_LPAD,
    STRFNN_LTRIM,
    STRFNN_REPEAT,
    STRFNN_REPLACE,
    STRFNN_RPAD,
    STRFNN_RTRIM,
    STRFNN_STRPOS,
    STRFNN_STRPTIME,
    STRFNN_TRANSLATE,
    STRFNN_TRIM,
    STRFNN_TRY_STRPTIME,
    UN_NOT,
    string_fn_n_arity,
    string_fn_n_name,
)
from plan_expr.scalar_value import ScalarValue

from batch_eval.conjunction import evaluate_filter_narrowed
from batch_eval.eval_column import _eval_column_expr
from batch_eval.predicate_null_scope import (
    _compute_predicate_input_validity,
    predicate_null_scope_refusal,
    predicate_null_scope_unhandled_tag,
)


# ---------------------------------------------------------------------------
# strptime / try_strptime under a filter
# ---------------------------------------------------------------------------
#
#   row  s             u      strptime(s) < 2027-02-01
#   0    01/15/2027    NULL   TRUE
#   1    NULL          1      UNKNOWN  (stores "01/01/2027", which is less)
#   2    03/10/2027    NULL   FALSE
#   3    12/31/2026    1      TRUE
#   4    02/01/2027    1      FALSE    (equal is not less)
#
# `try_rows` adds two rows `strptime` cannot parse:
#   5    13/01/2027    1      UNKNOWN  (no month 13)
#   6    not a date    1      UNKNOWN
#
# `u` is NULL on a TRUE row and on a FALSE row and is read by nothing, so the
# all-columns fallback drops rows 0 and 2 and is caught.

comptime _FMT = "%m/%d/%Y"
# 2027-02-01 00:00:00 UTC: day 20850 since the epoch, in microseconds.
comptime _FEB_1_2027_MICROS: Int64 = 20850 * 86400 * 1000000


def _date_batch(try_rows: Bool) raises -> RecordBatch:
    var vals: List[String] = [
        String("01/15/2027"),
        String("01/01/2027"),
        String("03/10/2027"),
        String("12/31/2026"),
        String("02/01/2027"),
    ]
    var valid: List[Bool] = [True, False, True, True, True]
    if try_rows:
        vals.append(String("13/01/2027"))
        valid.append(True)
        vals.append(String("not a date"))
        valid.append(True)
    var n = len(vals)
    var u = PrimitiveArray[DType.int64].allocate_nullable(n)
    for i in range(n):
        u.set(i, Int64(1))
    u.validity.value().clear(0)
    u.validity.value().clear(2)
    u.null_count = 2
    var sb = SchemaBuilder()
    sb.add_field(Field(String("s"), ArrowType.STRING, True))
    sb.add_field(Field(String("u"), ArrowType.INT64, True))
    var rbb = RecordBatchBuilder()
    rbb.add_column(
        Column.from_string(StringArray.from_strings_with_validity(vals, valid))
    )
    rbb.add_column(Column.from_primitive[DType.int64](u^))
    return rbb.build(sb.build())


def _parse(op: UInt8) -> Expr:
    var args = List[Expr]()
    args.append(Expr.col_ref(String("s")))
    args.append(Expr.literal(ScalarValue.from_string(String(_FMT))))
    return Expr.string_fn_n(op, args^)


def _parsed_before_feb(op: UInt8) -> Expr:
    return Expr.binary(
        BIN_LT,
        _parse(op),
        Expr.literal(ScalarValue.timestamp_micros(_FEB_1_2027_MICROS)),
    )


def _kept(batch: RecordBatch, pred: Expr) raises -> List[Int]:
    var sv = evaluate_filter_narrowed(batch, pred)
    var out = List[Int]()
    for i in range(sv.length()):
        out.append(Int(sv.indices.get_typed[Scalar[DType.int32]](i)))
    return out^


def _assert_rows(label: String, got: List[Int], want: List[Int]) raises:
    var text = String("[")
    for i in range(len(got)):
        if i > 0:
            text += ", "
        text += String(got[i])
    text += "]"
    assert_equal(len(got), len(want), label + " kept " + text)
    for i in range(len(want)):
        assert_equal(got[i], want[i], label + " kept " + text)


def test_strptime_below_a_timestamp_keeps_the_rows_parsed_below_it() raises:
    var batch = _date_batch(False)
    var pred = _parsed_before_feb(STRFNN_STRPTIME)
    assert_equal(predicate_null_scope_unhandled_tag(pred, batch.schema), -1)
    _assert_rows("strptime(s) < 2027-02-01", _kept(batch, pred), [0, 3])


def test_not_strptime_below_a_timestamp_keeps_unknown_rows_out() raises:
    var batch = _date_batch(False)
    var pred = Expr.unary(UN_NOT, _parsed_before_feb(STRFNN_STRPTIME))
    _assert_rows("NOT (strptime(s) < 2027-02-01)", _kept(batch, pred), [2, 4])


def test_try_strptime_drops_unparsable_rows_as_unknown() raises:
    var batch = _date_batch(True)
    var pred = _parsed_before_feb(STRFNN_TRY_STRPTIME)
    assert_equal(predicate_null_scope_unhandled_tag(pred, batch.schema), -1)
    _assert_rows("try_strptime(s) < 2027-02-01", _kept(batch, pred), [0, 3])


def test_not_try_strptime_keeps_unparsable_rows_out() raises:
    var batch = _date_batch(True)
    var pred = Expr.unary(UN_NOT, _parsed_before_feb(STRFNN_TRY_STRPTIME))
    _assert_rows(
        "NOT (try_strptime(s) < 2027-02-01)", _kept(batch, pred), [2, 4]
    )


def test_strptime_filter_raises_duckdbs_error_on_unparsable_text() raises:
    var batch = _date_batch(True)
    var got = String("no error")
    try:
        _ = _kept(batch, _parsed_before_feb(STRFNN_STRPTIME))
    except err:
        got = String(err)
    assert_equal(
        got,
        "Invalid Input Error: Could not parse string \"13/01/2027\" according"
        " to format specifier \"%m/%d/%Y\"\n13/01/2027\n^\nError: Month out"
        " of range, expected a value between 1 and 12",
    )


# ---------------------------------------------------------------------------
# concat and concat_ws, whose NULL rules are their own
# ---------------------------------------------------------------------------
#
#   row  sep   a     b     concat(a, b)  concat_ws(sep, a, b)
#   0    "-"   "x"   "y"   "xy"          "x-y"
#   1    "-"   NULL  "xy"  "xy"          "xy"
#   2    NULL  "x"   "y"   "xy"          NULL
#   3    "-"   "x"   NULL  "x"           "x"
#   4    "-"   "q"   "r"   "qr"          "q-r"
#
# NULL rows store "-" / "x" / "y", the values that would match.


def _text_batch() raises -> RecordBatch:
    var sb = SchemaBuilder()
    sb.add_field(Field(String("sep"), ArrowType.STRING, True))
    sb.add_field(Field(String("a"), ArrowType.STRING, True))
    sb.add_field(Field(String("b"), ArrowType.STRING, True))
    var rbb = RecordBatchBuilder()
    rbb.add_column(
        Column.from_string(
            StringArray.from_strings_with_validity(
                [
                    String("-"),
                    String("-"),
                    String("-"),
                    String("-"),
                    String("-"),
                ],
                [True, True, False, True, True],
            )
        )
    )
    rbb.add_column(
        Column.from_string(
            StringArray.from_strings_with_validity(
                [
                    String("x"),
                    String("x"),
                    String("x"),
                    String("x"),
                    String("q"),
                ],
                [True, False, True, True, True],
            )
        )
    )
    rbb.add_column(
        Column.from_string(
            StringArray.from_strings_with_validity(
                [
                    String("y"),
                    String("xy"),
                    String("y"),
                    String("y"),
                    String("r"),
                ],
                [True, True, True, False, True],
            )
        )
    )
    return rbb.build(sb.build())


def _fn(op: UInt8, names: List[String]) -> Expr:
    var args = List[Expr]()
    for i in range(len(names)):
        args.append(Expr.col_ref(names[i]))
    return Expr.string_fn_n(op, args^)


def _equals(var e: Expr, s: String) -> Expr:
    return Expr.binary(BIN_EQ, e^, Expr.literal(ScalarValue.from_string(s)))


def test_concat_keeps_a_row_whose_null_argument_it_skips() raises:
    var batch = _text_batch()
    var pred = _equals(_fn(STRFNN_CONCAT, [String("a"), String("b")]), "xy")
    assert_true(
        not _compute_predicate_input_validity(pred, batch),
        "concat is never NULL, so it names no input column",
    )
    _assert_rows("concat(a, b) = 'xy'", _kept(batch, pred), [0, 1, 2])
    _assert_rows(
        "NOT (concat(a, b) = 'xy')",
        _kept(batch, Expr.unary(UN_NOT, pred.copy())),
        [3, 4],
    )


def test_concat_ws_is_unknown_only_where_its_separator_is_null() raises:
    var batch = _text_batch()
    var node = _fn(STRFNN_CONCAT_WS, [String("sep"), String("a"), String("b")])
    var iv = _compute_predicate_input_validity(node, batch)
    assert_true(Bool(iv), "the separator's validity is the node's")
    for i in range(batch.num_rows()):
        assert_equal(iv.value().test(i), i != 2, "row " + String(i))
    var pred = _equals(node^, "xy")
    _assert_rows("concat_ws(sep, a, b) = 'xy'", _kept(batch, pred), [1])
    _assert_rows(
        "NOT (concat_ws(sep, a, b) = 'xy')",
        _kept(batch, Expr.unary(UN_NOT, pred.copy())),
        [0, 3, 4],
    )


def test_concat_ws_with_no_argument_names_no_column() raises:
    # The evaluator refuses this node by its arity; the walk must not index
    # a separator it does not have.
    var batch = _text_batch()
    var node = Expr.string_fn_n(STRFNN_CONCAT_WS, List[Expr]())
    assert_equal(predicate_null_scope_unhandled_tag(node, batch.schema), -1)
    assert_true(not _compute_predicate_input_validity(node, batch))


# ---------------------------------------------------------------------------
# Every declared op: the walk's validity is the evaluator's
# ---------------------------------------------------------------------------
#
# Six rows. `s1`, `s2`, `s3` are three-character text (equal lengths, so
# `hamming` answers; non-empty, so `jaccard` answers), `n` is a count, `d` a
# date `strptime` parses. Each column is NULL on its own row, so a node that
# reads a column the walk did not name, or the other way round, differs on
# that row.
#
#   column  NULL at
#   s1      0
#   s2      1
#   s3      2
#   n       3
#   d       4
#   (row 5 is NULL nowhere)

comptime _ROWS = 6


def _every_op_batch() raises -> RecordBatch:
    var sb = SchemaBuilder()
    var rbb = RecordBatchBuilder()
    var names: List[String] = [String("s1"), String("s2"), String("s3")]
    var texts: List[String] = [String("abc"), String("bcd"), String("cde")]
    for c in range(3):
        var vals = List[String]()
        var valid = List[Bool]()
        for i in range(_ROWS):
            vals.append(texts[c])
            valid.append(i != c)
        sb.add_field(Field(names[c], ArrowType.STRING, True))
        rbb.add_column(
            Column.from_string(
                StringArray.from_strings_with_validity(vals, valid)
            )
        )
    var n = PrimitiveArray[DType.int64].allocate_nullable(_ROWS)
    for i in range(_ROWS):
        n.set(i, Int64(5))
    n.validity.value().clear(3)
    n.null_count = 1
    sb.add_field(Field(String("n"), ArrowType.INT64, True))
    rbb.add_column(Column.from_primitive[DType.int64](n^))
    var dvals = List[String]()
    var dvalid = List[Bool]()
    for i in range(_ROWS):
        dvals.append(String("01/15/2027"))
        dvalid.append(i != 4)
    sb.add_field(Field(String("d"), ArrowType.STRING, True))
    rbb.add_column(
        Column.from_string(
            StringArray.from_strings_with_validity(dvals, dvalid)
        )
    )
    return rbb.build(sb.build())


def _col(name: String) -> Expr:
    return Expr.col_ref(name)


def _node_for(op: UInt8) raises -> Expr:
    """A well-formed call of `op` over the fixture's columns."""
    var args = List[Expr]()
    if op == STRFNN_STRPTIME or op == STRFNN_TRY_STRPTIME:
        args.append(_col("d"))
        args.append(Expr.literal(ScalarValue.from_string(String(_FMT))))
    elif op == STRFNN_REPEAT:
        args.append(_col("s1"))
        args.append(_col("n"))
    elif op == STRFNN_LPAD or op == STRFNN_RPAD:
        args.append(_col("s1"))
        args.append(_col("n"))
        args.append(_col("s2"))
    elif (
        op == STRFNN_CONCAT
        or op == STRFNN_CONCAT_WS
        or op == STRFNN_REPLACE
        or op == STRFNN_TRANSLATE
    ):
        args.append(_col("s1"))
        args.append(_col("s2"))
        args.append(_col("s3"))
    elif (
        op == STRFNN_STRPOS
        or op == STRFNN_LEVENSHTEIN
        or op == STRFNN_DAMERAU_LEVENSHTEIN
        or op == STRFNN_HAMMING
        or op == STRFNN_JARO
        or op == STRFNN_JARO_WINKLER
        or op == STRFNN_JACCARD
        or op == STRFNN_TRIM
        or op == STRFNN_LTRIM
        or op == STRFNN_RTRIM
    ):
        args.append(_col("s1"))
        args.append(_col("s2"))
    else:
        raise Error(
            "this test builds no call of op "
            + String(Int(op))
            + " ("
            + string_fn_n_name(op)
            + "); add one, and a rule for it in the null-scope walk"
        )
    return Expr.string_fn_n(op, args^)


def test_every_declared_op_scopes_the_nulls_its_evaluator_produces() raises:
    var batch = _every_op_batch()
    var checked = 0
    for k in range(256):
        var op = UInt8(k)
        if string_fn_n_arity(op) == 0:
            continue
        var node = _node_for(op)
        var label = string_fn_n_name(op)
        assert_equal(
            predicate_null_scope_unhandled_tag(node, batch.schema),
            -1,
            label + ": the walk has a rule",
        )
        var col = _eval_column_expr(node, batch)
        var iv = _compute_predicate_input_validity(node, batch)
        for i in range(_ROWS):
            var walk_null = Bool(iv) and not iv.value().test(i)
            assert_equal(
                walk_null,
                col.is_null_at(i),
                label + ": row " + String(i),
            )
        checked += 1
    assert_true(checked > 0, "string_fn_n_arity declares no op")


def test_an_op_with_no_rule_is_refused_by_name() raises:
    var batch = _every_op_batch()
    var args = List[Expr]()
    args.append(_col("s1"))
    args.append(_col("s2"))
    var node = Expr.string_fn_n(UInt8(255), args^)
    var pred = _equals(node^, "abc")
    var tag = predicate_null_scope_unhandled_tag(pred, batch.schema)
    assert_equal(tag, Int(EXPR_STRING_FN_N))
    assert_equal(
        predicate_null_scope_refusal(tag),
        "`EXPR_STRING_FN_N` has no arm in the NULL-collapse walk"
        " (`predicate_null_scope._collect_predicate_col_refs`), so the columns"
        " whose validity this predicate depends on cannot be derived",
    )


def main() raises:
    TestSuite.discover_tests[__functions_in_module()]().run()
