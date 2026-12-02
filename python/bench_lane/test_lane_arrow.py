"""The answer conversion and the ORDER BY keys (lane_arrow.py, corpus_keys.py).

    <prefix>/bin/python3.13 -I test_lane_arrow.py --site <dir> [--host-lib <lib>]...
        --corpus <dir> --lane-dir <dir>

Run by wheel_install_run.py (python/bench_lane/BUCK `arrow_test`). Each case
builds a pyarrow table and holds what the lane contract says of its declared
types and its rows line, or builds a query text and holds the keys read from
its ORDER BY. The cases:

- test_each_integer_width_has_its_declared_type
- test_floats_decimals_text_dates_and_booleans_have_their_declared_types
- test_unsupported_types_are_refused_by_name
- test_a_dictionary_column_is_decoded_before_its_type_is_named
- test_integers_text_and_booleans_render_as_json
- test_floats_render_shortest_round_trip_with_bare_nan_and_infinities
- test_a_float32_renders_in_its_own_shortest_form
- test_decimals_render_as_exact_quoted_text
- test_dates_render_as_quoted_iso_text
- test_null_renders_as_null_in_every_type
- test_a_rows_line_is_one_json_array_of_objects_in_column_order
- test_an_answer_with_no_rows_still_has_its_types
- test_duplicate_column_names_are_refused
- test_an_unsupported_column_refuses_the_rows_line
- test_order_keys_read_direction_nulls_and_positions
- test_order_by_of_a_subquery_and_text_is_not_the_top_level
- test_order_by_that_names_no_output_column_is_refused
- test_order_keys_equal_the_order_by_of_every_corpus_query
- test_corpus_queries_are_read_from_the_corpus_files
"""

import datetime
import json
import math
import os
import sys
from decimal import Decimal


def _lane_dir(argv):
    return os.path.abspath(argv[argv.index("--lane-dir") + 1])


sys.path.insert(0, _lane_dir(sys.argv))

import pyarrow as pa  # noqa: E402

import corpus_keys  # noqa: E402
import lane_arrow  # noqa: E402
import lane_harness  # noqa: E402


def refused(call):
    try:
        call()
    except lane_arrow.Refusal as e:
        return e.construct
    raise AssertionError("no refusal")


def test_each_integer_width_has_its_declared_type():
    table = pa.table(
        {
            "a": pa.array([1], pa.int8()),
            "b": pa.array([1], pa.int16()),
            "c": pa.array([1], pa.int32()),
            "d": pa.array([1], pa.int64()),
            "e": pa.array([1], pa.uint8()),
            "f": pa.array([1], pa.uint16()),
            "g": pa.array([1], pa.uint32()),
            "h": pa.array([1], pa.uint64()),
        }
    )
    assert lane_arrow.types_of(table) == [
        "TINYINT", "SMALLINT", "INTEGER", "BIGINT", "UTINYINT", "USMALLINT", "UINTEGER", "UBIGINT",
    ]


def test_floats_decimals_text_dates_and_booleans_have_their_declared_types():
    table = pa.table(
        {
            "a": pa.array([1.5], pa.float32()),
            "b": pa.array([1.5], pa.float64()),
            "c": pa.array([Decimal("1.50")], pa.decimal128(15, 2)),
            "d": pa.array([Decimal("7")], pa.decimal128(38, 0)),
            "e": pa.array(["x"], pa.string()),
            "f": pa.array(["x"], pa.large_string()),
            "g": pa.array(["x"], pa.string_view()),
            "h": pa.array([datetime.date(2026, 9, 1)], pa.date32()),
            "i": pa.array([True], pa.bool_()),
        }
    )
    assert lane_arrow.types_of(table) == [
        "FLOAT", "DOUBLE", "DECIMAL(15,2)", "DECIMAL(38,0)", "VARCHAR", "VARCHAR", "VARCHAR", "DATE", "BOOLEAN",
    ]


def test_unsupported_types_are_refused_by_name():
    unsupported = {
        "timestamp": pa.array([datetime.datetime(2026, 9, 1)], pa.timestamp("us")),
        "date64": pa.array([datetime.date(2026, 9, 1)], pa.date64()),
        "list": pa.array([[1]], pa.list_(pa.int64())),
        "struct": pa.array([{"a": 1}], pa.struct([("a", pa.int64())])),
        "binary": pa.array([b"x"], pa.binary()),
        "decimal256": pa.array([Decimal("1.5")], pa.decimal256(40, 1)),
        "null": pa.array([None], pa.null()),
        "time": pa.array([datetime.time(1, 2)], pa.time64("us")),
    }
    for name, column in unsupported.items():
        table = pa.table({"ok": pa.array([1], pa.int64()), name: column})
        assert refused(lambda: lane_arrow.types_of(table)) == "result_type_unsupported", name
    assert lane_arrow.REFUSED_TYPE == "result_type_unsupported"


def test_a_dictionary_column_is_decoded_before_its_type_is_named():
    words = pa.DictionaryArray.from_arrays(pa.array([1, 0, 1], pa.int8()), pa.array(["a", "b"]))
    numbers = pa.DictionaryArray.from_arrays(pa.array([0, 0, 1], pa.int32()), pa.array([10, 20], pa.int64()))
    table = pa.table({"w": words, "n": numbers})
    assert lane_arrow.types_of(table) == ["VARCHAR", "BIGINT"]
    assert json.loads(lane_arrow.rows_text(table)) == [{"w": "b", "n": 10}, {"w": "a", "n": 10}, {"w": "b", "n": 20}]
    stamps = pa.DictionaryArray.from_arrays(pa.array([0], pa.int8()), pa.array([datetime.datetime(2026, 9, 1)], pa.timestamp("us")))
    assert refused(lambda: lane_arrow.types_of(pa.table({"t": stamps}))) == "result_type_unsupported"


def test_integers_text_and_booleans_render_as_json():
    table = pa.table(
        {
            "i": pa.array([-3, 0, 9007199254740993], pa.int64()),
            "u": pa.array([0, 1, 18446744073709551615], pa.uint64()),
            "s": pa.array(['a "quoted" \\ line\nbreak', "café ☃", ""], pa.string()),
            "b": pa.array([True, False, True], pa.bool_()),
        }
    )
    text = lane_arrow.rows_text(table)
    assert "\n" not in text, "a line break inside a value is escaped"
    assert '"i":9007199254740993' in text and '"u":18446744073709551615' in text
    assert '"s":"café ☃"' in text, "text is written as UTF-8, not escaped"
    assert '"b":true' in text and '"b":false' in text
    parsed = json.loads(text)
    assert parsed[0]["s"] == 'a "quoted" \\ line\nbreak' and parsed[2]["s"] == ""
    assert [r["i"] for r in parsed] == [-3, 0, 9007199254740993]


def test_floats_render_shortest_round_trip_with_bare_nan_and_infinities():
    values = [0.1, 1 / 3, 1e22, 1.5e-7, -0.0, 100.0, float("nan"), float("inf"), float("-inf"), 123456789.12345679]
    text = lane_arrow.rows_text(pa.table({"f": pa.array(values, pa.float64())}))
    assert text == (
        '[{"f":0.1},{"f":0.3333333333333333},{"f":1e+22},{"f":1.5e-07},{"f":-0.0},{"f":100.0},'
        '{"f":NaN},{"f":Infinity},{"f":-Infinity},{"f":123456789.12345679}]'
    ), text
    back = [r["f"] for r in json.loads(text)]
    for want, got in zip(values, back):
        assert (math.isnan(want) and math.isnan(got)) or (want == got and math.copysign(1, want) == math.copysign(1, got))


def test_a_float32_renders_in_its_own_shortest_form():
    text = lane_arrow.rows_text(pa.table({"f": pa.array([0.1, 16777216.0, 3.4028234663852886e38, float("nan")], pa.float32())}))
    assert text == '[{"f":0.1},{"f":16777216.0},{"f":3.4028235e+38},{"f":NaN}]', text


def test_decimals_render_as_exact_quoted_text():
    table = pa.table(
        {
            "d": pa.array([Decimal("123.4500"), Decimal("-0.05"), Decimal("0.00"), None], pa.decimal128(38, 4)),
            "z": pa.array([Decimal("7"), Decimal("-120"), Decimal("1000000"), Decimal("0")], pa.decimal128(38, 0)),
            "w": pa.array([Decimal("1234567890123456789012345678901234.5678")] * 4, pa.decimal128(38, 4)),
        }
    )
    parsed = lane_arrow.cell_texts(table)
    assert parsed[0] == ['"123.4500"', '"-0.0500"', '"0.0000"', "null"]
    assert parsed[1] == ['"7"', '"-120"', '"1000000"', '"0"']
    assert parsed[2][0] == '"1234567890123456789012345678901234.5678"'


def test_dates_render_as_quoted_iso_text():
    table = pa.table({"d": pa.array([datetime.date(2026, 9, 1), datetime.date(1992, 1, 2), datetime.date(1, 1, 1)], pa.date32())})
    assert lane_arrow.cell_texts(table)[0] == ['"2026-09-01"', '"1992-01-02"', '"0001-01-01"']


def test_null_renders_as_null_in_every_type():
    columns = {
        "i": pa.array([None], pa.int32()),
        "f": pa.array([None], pa.float64()),
        "g": pa.array([None], pa.float32()),
        "d": pa.array([None], pa.decimal128(15, 2)),
        "s": pa.array([None], pa.string()),
        "t": pa.array([None], pa.date32()),
        "b": pa.array([None], pa.bool_()),
    }
    assert lane_arrow.rows_text(pa.table(columns)) == "[" + json.dumps({k: None for k in columns}, separators=(",", ":")) + "]"


def test_a_rows_line_is_one_json_array_of_objects_in_column_order():
    table = pa.table(
        {
            "zeta": pa.array([1, 2], pa.int64()),
            "alpha": pa.array(["a", "b"], pa.string()),
            "mid": pa.array([0.5, 1.5], pa.float64()),
        }
    )
    text = lane_arrow.rows_text(table)
    assert "\n" not in text
    assert text == '[{"zeta":1,"alpha":"a","mid":0.5},{"zeta":2,"alpha":"b","mid":1.5}]'
    assert lane_arrow.row_arrays_text(table) == '[[1,"a",0.5],[2,"b",1.5]]'


def test_an_answer_with_no_rows_still_has_its_types():
    table = pa.table({"a": pa.array([], pa.int64()), "b": pa.array([], pa.string())})
    assert lane_arrow.rows_text(table) == "[]"
    assert lane_arrow.types_of(table) == ["BIGINT", "VARCHAR"]


def test_duplicate_column_names_are_refused():
    table = pa.Table.from_arrays([pa.array([1]), pa.array([2])], names=["a", "a"])
    try:
        lane_arrow.rows_text(table)
    except ValueError as e:
        assert "duplicate column names" in str(e), str(e)
    else:
        raise AssertionError("duplicate names were rendered")


def test_an_unsupported_column_refuses_the_rows_line():
    table = pa.table({"t": pa.array([datetime.datetime(2026, 9, 1)], pa.timestamp("us"))})
    assert refused(lambda: lane_arrow.rows_text(table)) == "result_type_unsupported"


def test_order_keys_read_direction_nulls_and_positions():
    columns = ["a", "b", "c"]
    sql = "select a, b, c from t order by c desc, a, b desc nulls first, 1 asc nulls last limit 5"
    assert corpus_keys.order_keys_of(sql, columns) == (
        (2, True, False),
        (0, False, False),
        (1, True, True),
        (0, False, False),
    )
    assert corpus_keys.order_keys_of("select a from t where a > 1", ["a"]) == ()
    assert corpus_keys.order_keys_of("SELECT a FROM t ORDER BY a", ["a"]) == ((0, False, False),)


def test_order_by_of_a_subquery_and_text_is_not_the_top_level():
    sql = "select a from (select a from t order by a desc limit 3) as s where a <> 'order by b' order by a"
    assert corpus_keys.order_keys_of(sql, ["a"]) == ((0, False, False),)
    assert corpus_keys.order_keys_of("select a from (select a from t order by a) as s", ["a"]) == ()


def test_order_by_that_names_no_output_column_is_refused():
    try:
        corpus_keys.order_keys_of("select a from t order by z", ["a"])
    except ValueError as e:
        assert "'z'" in str(e), str(e)
    else:
        raise AssertionError("a key that is not an output column was accepted")


def test_order_keys_equal_the_order_by_of_every_corpus_query(corpus):
    assert sorted(corpus_keys.ORDER_KEYS) == sorted(corpus_keys.KEYS)
    assert sorted(corpus) == sorted(corpus_keys.KEYS)
    for key, sql in corpus.items():
        found = corpus_keys.order_keys_of(sql, _OUTPUT.get(key, []))
        assert found == corpus_keys.ORDER_KEYS[key], "{}: {} against {}".format(key, found, corpus_keys.ORDER_KEYS[key])


# The output columns of the queries that have an ORDER BY, as the SQL names
# them; the reference (tiny_reference.py) holds ORDER_KEYS to the columns
# DuckDB reports.
_OUTPUT = {
    "tpch/q1": ["l_returnflag", "l_linestatus", "sum_qty", "sum_base_price", "sum_disc_price", "sum_charge", "avg_qty", "avg_price", "avg_disc", "count_order"],
    "tpch/q2": ["s_acctbal", "s_name", "n_name", "p_partkey", "p_mfgr", "s_address", "s_phone", "s_comment"],
    "tpch/q3": ["l_orderkey", "revenue", "o_orderdate", "o_shippriority"],
    "tpch/q4": ["o_orderpriority", "order_count"],
    "tpch/q5": ["n_name", "revenue"],
    "tpch/q7": ["supp_nation", "cust_nation", "l_year", "revenue"],
    "tpch/q8": ["o_year", "mkt_share"],
    "tpch/q9": ["nation", "o_year", "sum_profit"],
    "tpch/q10": ["c_custkey", "c_name", "revenue", "c_acctbal", "n_name", "c_address", "c_phone", "c_comment"],
    "tpch/q11": ["ps_partkey", "value"],
    "tpch/q12": ["l_shipmode", "high_line_count", "low_line_count"],
    "tpch/q13": ["c_count", "custdist"],
    "tpch/q15": ["s_suppkey", "s_name", "s_address", "s_phone", "total_revenue"],
    "tpch/q16": ["p_brand", "p_type", "p_size", "supplier_cnt"],
    "tpch/q18": ["c_name", "c_custkey", "o_orderkey", "o_orderdate", "o_totalprice", "sum(l_quantity)"],
    "tpch/q20": ["s_name", "s_address"],
    "tpch/q21": ["s_name", "numwait"],
    "tpch/q22": ["cntrycode", "numcust", "totacctbal"],
}


def test_corpus_queries_are_read_from_the_corpus_files(corpus):
    assert sorted(corpus) == sorted(corpus_keys.KEYS)
    assert corpus["tpch/q6"].lstrip().startswith("select")
    assert "from x group by id1" in corpus["h2o/q1"]
    assert "using (id5)" in corpus["h2o/j4"]
    assert "limit 100" in corpus["tpch/q2"]


def main(argv):
    opts = lane_harness.parse_args(argv, valued=("--corpus", "--lane-dir"))
    with open(os.path.join(opts["corpus"], "tpch.mojo"), encoding="utf-8") as f:
        tpch = f.read()
    with open(os.path.join(opts["corpus"], "h2o.mojo"), encoding="utf-8") as f:
        h2o = f.read()
    corpus = corpus_keys.corpus_queries(tpch, h2o)
    names = sorted(n for n in globals() if n.startswith("test_"))
    for name in names:
        function = globals()[name]
        function(corpus) if function.__code__.co_argcount else function()
        print("ok", name)
    print("{} cases pass".format(len(names)))


if __name__ == "__main__":
    main(sys.argv[1:])
