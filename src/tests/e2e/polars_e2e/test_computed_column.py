"""(polars, computed_column) of the surface capability matrix: komira.pl answers as polars does.

Each program, written once for both modules, runs through komira.pl (its frame
encoded as a plan and run by `komira_plan_stream`) and through the pinned
polars, and the two answers must be the same frame (polars_oracle.py says how
they are compared, and over which files). The programs cover expressions in
select and with_columns, with polars' output names (the leftmost column,
`literal` for a literal on the left, keyword names); true division, and floor
division and modulo with negative operands, by a negative divisor and by zero
(null for integers); int literals beside an int32 column; with_columns that
replaces a column and appends one.

    test_computed_column.py --lib-dir <dir> --runtime-dir <dir>

`<dir>/libkomira/` is `//src/so:libkomira[runnable]`.
"""

import sys

import polars_oracle

# (name, program, ordered): polars_oracle.py.
CASES = [
    (
        "select_exprs_named_by_leftmost_column",
        lambda P, lf, rf: lf.select(
            P.col("id"),
            P.col("x") + 1,
            (P.col("y") * P.col("x")).alias("yx"),
            (P.col("id") - 100).alias("d"),
        ),
        False,
    ),
    ("literal_on_the_left_is_named_literal", lambda P, lf, rf: lf.select(P.col("id"), 10 - P.col("x")), False),
    ("named_keyword_outputs", lambda P, lf, rf: lf.select("id", twice=P.col("x") * 2), False),
    (
        "true_division",
        lambda P, lf, rf: lf.filter(P.col("y") != 0).select(
            "id",
            (P.col("x") / 2).alias("half"),
            (P.col("x") / P.col("y")).alias("ratio"),
            (P.col("i32") / P.col("x")).alias("narrow"),
        ),
        False,
    ),
    (
        "floor_division_and_modulo",
        lambda P, lf, rf: lf.select(
            "id",
            (P.col("x") // 3).alias("fd"),
            (P.col("x") % 3).alias("md"),
            (P.col("x") // -3).alias("fdn"),
            (P.col("x") % -3).alias("mdn"),
            (-7 // P.col("i32")).alias("rfd"),
            (-7 % P.col("i32")).alias("rmd"),
        ),
        False,
    ),
    (
        "integer_division_by_zero_is_null",
        lambda P, lf, rf: lf.select("id", (P.col("x") // 0).alias("fd"), (P.col("x") % 0).alias("md")),
        False,
    ),
    (
        "float_floor_division_and_modulo",
        lambda P, lf, rf: lf.select("id", (P.col("y") // 2).alias("fd"), (P.col("y") % -2).alias("md")),
        False,
    ),
    (
        "int32_columns_and_literals",
        lambda P, lf, rf: lf.select(
            "id",
            (P.col("i32") + 1).alias("plus"),
            (2 * P.col("i32")).alias("twice"),
            P.col("i32").fill_null(0).alias("filled"),
            P.when(P.col("i32") > 3).then(P.col("i32")).otherwise(-1).alias("capped"),
            P.col("f32").fill_null(0.5).alias("f32_filled"),
            (P.col("f32") * 2).alias("f32_twice"),
        ),
        False,
    ),
    (
        "with_columns_replaces_and_appends",
        lambda P, lf, rf: lf.with_columns(P.col("x") + 1, (P.col("y") * 2).alias("y2"), z=P.lit(1)),
        False,
    ),
]

if __name__ == "__main__":
    polars_oracle.main(sys.argv[1:], "computed_column", cases=CASES)
