"""(polars, string_functions) of the surface capability matrix: komira.pl answers as polars does.

Each program, written once for both modules, runs through komira.pl (its frame
encoded as a plan and run by `komira_plan_stream`) and through the pinned
polars, and the two answers must be the same frame (polars_oracle.py says how
they are compared, and over which files). The programs cover to_lowercase,
to_uppercase, len_chars, starts_with, ends_with and a literal contains, over
strings with nulls, and a literal contains as a filter; strip_chars,
strip_chars_start and strip_chars_end of whitespace and of characters given;
`+` of two strings and of a string and a literal, and concat_str with a
separator, null where an operand is, and with ignore_nulls=True; split into a
list per row; and the same verbs over the empty file.

    test_string_functions.py --lib-dir <dir> --runtime-dir <dir>

`<dir>/libkomira/` is `//src/so:libkomira[runnable]`.
"""

import sys

import polars_oracle

# (name, program, ordered): polars_oracle.py.
CASES = [
    (
        "strings",
        lambda P, lf, rf: lf.select(
            "id",
            P.col("s").str.to_lowercase().alias("lo"),
            P.col("s").str.to_uppercase().alias("up"),
            P.col("s").str.len_chars().alias("n"),
            P.col("s").str.starts_with("a").alias("sw"),
            P.col("s").str.ends_with("e").alias("ew"),
            P.col("s").str.contains("an", literal=True).alias("has"),
        ),
        False,
    ),
    ("string_filter", lambda P, lf, rf: lf.filter(P.col("s").str.contains("p", literal=True)), False),
    (
        "strip_chars",
        lambda P, lf, rf: lf.select(
            "id",
            P.col("s").str.strip_chars().alias("ws"),
            P.col("s").str.strip_chars("Aaep").alias("both"),
            P.col("s").str.strip_chars_start("Aab").alias("start"),
            P.col("s").str.strip_chars_end("e ").alias("end"),
        ),
        False,
    ),
    (
        "concat",
        lambda P, lf, rf: lf.select(
            "id",
            (P.col("s") + P.col("g")).alias("plus"),
            (P.col("s") + "!").alias("plus_lit"),
            P.concat_str([P.col("s"), P.col("g")], separator="-").alias("cat"),
            P.concat_str([P.col("s"), P.col("g")], separator="-", ignore_nulls=True).alias("cat_ws"),
        ),
        False,
    ),
    ("split", lambda P, lf, rf: lf.select("id", P.col("s").str.split("a").alias("parts")), False),
]

EMPTY = [
    (
        "empty_strings",
        lambda P, lf, rf: lf.select(
            "id",
            P.col("s").str.strip_chars().alias("ws"),
            (P.col("s") + P.col("g")).alias("plus"),
            P.concat_str([P.col("s"), P.col("g")], separator="-", ignore_nulls=True).alias("cat_ws"),
        ),
        False,
    ),
]

if __name__ == "__main__":
    polars_oracle.main(sys.argv[1:], "string_functions", cases=CASES, empty=EMPTY)
