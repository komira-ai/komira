"""The comparison policy of the lane tests (lane_compare.py): the cases that
must pass and the answers that must be refused.

    <prefix>/bin/python3.13 -I test_lane_compare.py --site <dir> [--host-lib <lib>]...
        --lane-dir <dir>

Run by wheel_install_run.py (python/bench_lane/BUCK `compare_test`). Each case
holds a reference entry of answers.json and an answer, and asserts the
differences the policy reports, none for an answer the runner accepts. The
cases:

- test_rows_are_a_multiset_when_the_query_has_no_order
- test_rows_come_in_the_order_by_order_and_ties_in_any_order
- test_a_wrong_column_name_or_row_count_is_refused
- test_a_wrong_or_missing_row_is_refused
- test_floats_are_equal_within_the_runners_tolerance
- test_nan_equals_nan_and_null_equals_null_only
- test_integers_are_exact_and_are_not_floats
- test_text_dates_and_booleans_are_exact
- test_values_mode_compares_decimals_as_floats_and_ignores_types
- test_typed_mode_compares_exact_decimals_and_declared_types
- test_a_hugeint_is_a_decimal_of_38_digits_in_typed_mode
"""

import os
import sys


def _lane_dir(argv):
    return os.path.abspath(argv[argv.index("--lane-dir") + 1])


sys.path.insert(0, _lane_dir(sys.argv))

import lane_compare  # noqa: E402
import lane_harness  # noqa: E402


def reference(types, rows, keys=(), columns=None):
    return {
        "columns": columns or ["c{}".format(i) for i in range(len(types))],
        "types": types,
        "rows": rows,
        "order_keys": [list(k) for k in keys],
    }


def check(ref, rows, mode="values", types=None, columns=None):
    return lane_compare.compare_answer(ref, columns or ref["columns"], types or ref["types"], rows, mode)


def test_rows_are_a_multiset_when_the_query_has_no_order():
    ref = reference(["INTEGER", "VARCHAR"], [[1, "a"], [2, "b"], [2, "b"], [3, "c"]])
    assert check(ref, [[3, "c"], [2, "b"], [1, "a"], [2, "b"]]) == []
    assert check(ref, [[3, "c"], [2, "b"], [1, "a"], [1, "a"]]) != [], "a row twice instead of another"


def test_rows_come_in_the_order_by_order_and_ties_in_any_order():
    ref = reference(["VARCHAR", "INTEGER"], [["x", 3], ["y", 2], ["z", 2], ["w", 1]], keys=[(1, True, False)])
    assert check(ref, [["x", 3], ["z", 2], ["y", 2], ["w", 1]]) == [], "tied rows swapped"
    wrong = check(ref, [["y", 2], ["x", 3], ["z", 2], ["w", 1]])
    assert wrong and "out of order" in wrong[0], wrong
    ascending = check(ref, [["w", 1], ["y", 2], ["z", 2], ["x", 3]])
    assert ascending and "out of order" in ascending[0], ascending


def test_a_wrong_column_name_or_row_count_is_refused():
    ref = reference(["INTEGER"], [[1], [2]], columns=["a"])
    assert check(ref, [[1], [2]], columns=["b"]) != []
    short = check(ref, [[1]])
    assert short and "1 rows, the reference has 2" in short[0], short
    assert check(ref, [[1], [2], [3]]) != []


def test_a_wrong_or_missing_row_is_refused():
    ref = reference(["INTEGER", "DOUBLE"], [[1, 1.5], [2, 2.5]])
    assert check(ref, [[1, 1.5], [2, 2.5]]) == []
    assert check(ref, [[1, 1.5], [3, 2.5]]) != []
    assert check(ref, [[1, 1.5], [2, 3.5]]) != []


def test_floats_are_equal_within_the_runners_tolerance():
    ref = reference(["DOUBLE"], [[1000.0]])
    assert check(ref, [[1000.0000005]]) == [], "within 1e-6 absolute"
    assert check(ref, [[1000.00001]]) != [], "1e-5 apart is not within 1e-9 relative or 1e-6 absolute"
    big = reference(["DOUBLE"], [[1e9]])
    assert check(big, [[1e9 + 0.5]]) == [], "within 1e-9 relative"
    assert check(big, [[1e9 + 5.0]]) != []
    assert check(reference(["DOUBLE"], [[0.0]]), [[5e-7]]) == []
    assert check(reference(["DOUBLE"], [[0.0]]), [[2e-6]]) != []


def test_nan_equals_nan_and_null_equals_null_only():
    nan = float("nan")
    ref = reference(["DOUBLE", "VARCHAR"], [[nan, None]])
    assert check(ref, [[nan, None]]) == []
    assert check(ref, [[1.0, None]]) != []
    assert check(ref, [[None, None]]) != [], "NULL is not NaN"
    assert check(ref, [[nan, ""]]) != [], "NULL is not the empty text"
    assert check(reference(["DOUBLE"], [[1.0]]), [[None]]) != []


def test_integers_are_exact_and_are_not_floats():
    ref = reference(["BIGINT"], [[9007199254740993]])
    assert check(ref, [[9007199254740993]]) == []
    assert check(ref, [[9007199254740992]]) != [], "a float's neighbour is another integer"
    assert check(ref, [[9007199254740993.0]]) != [], "a float where the column is an integer"
    assert check(ref, [[True]]) != [], "a boolean is not an integer"


def test_text_dates_and_booleans_are_exact():
    ref = reference(["VARCHAR", "DATE", "BOOLEAN"], [["a", "2026-09-01", True]])
    assert check(ref, [["a", "2026-09-01", True]]) == []
    assert check(ref, [["A", "2026-09-01", True]]) != []
    assert check(ref, [["a", "2026-09-02", True]]) != []
    assert check(ref, [["a", "2026-09-01", False]]) != []
    assert check(ref, [["a", "2026-09-01", 1]]) != [], "1 is not true"


def test_values_mode_compares_decimals_as_floats_and_ignores_types():
    ref = reference(["DECIMAL(15,2)"], [["123.45"], ["-0.05"]])
    assert check(ref, [[123.45], [-0.05]], mode="values", types=["DOUBLE"]) == []
    assert check(ref, [[123], [-0.05]], mode="values", types=["BIGINT"]) != []
    assert check(ref, [["123.4500"], ["-0.05"]], mode="values") == [], "an exact decimal also reads as a float"
    assert check(ref, [[123.46], [-0.05]], mode="values") != []


def test_typed_mode_compares_exact_decimals_and_declared_types():
    ref = reference(["DECIMAL(15,2)", "BIGINT"], [["123.45", 1]])
    assert check(ref, [["123.45", 1]], mode="typed") == []
    assert check(ref, [["123.4500", 1]], mode="typed") == [], "the same value in another scale"
    assert check(ref, [["123.46", 1]], mode="typed") != []
    assert check(ref, [[123.45, 1]], mode="typed") != [], "a float where the answer must be a decimal"
    wrong_type = check(ref, [["123.45", 1]], mode="typed", types=["DECIMAL(15,2)", "INTEGER"])
    assert wrong_type and "INTEGER" in wrong_type[0], wrong_type
    assert check(ref, [["123.45", 1]], mode="values", types=["DOUBLE", "INTEGER"]) == []


def test_a_hugeint_is_a_decimal_of_38_digits_in_typed_mode():
    ref = reference(["HUGEINT"], [["170141183460469231731687303715884105727"]])
    assert check(ref, [["170141183460469231731687303715884105727"]], mode="typed", types=["DECIMAL(38,0)"]) == []
    assert check(ref, [["170141183460469231731687303715884105726"]], mode="typed", types=["DECIMAL(38,0)"]) != []
    assert check(ref, [["170141183460469231731687303715884105727"]], mode="typed", types=["DECIMAL(38,2)"]) != []
    assert check(ref, [["170141183460469231731687303715884105727"]], mode="typed", types=["BIGINT"]) != []


def main(argv):
    lane_harness.parse_args(argv, valued=("--lane-dir",))
    names = sorted(n for n in globals() if n.startswith("test_"))
    for name in names:
        globals()[name]()
        print("ok", name)
    print("{} cases pass".format(len(names)))


if __name__ == "__main__":
    main(sys.argv[1:])
