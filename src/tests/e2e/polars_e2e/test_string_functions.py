"""(polars, string_functions) of the surface capability matrix: komira.pl answers as polars does.

Each program, written once for both modules, runs through komira.pl (its frame
encoded as a plan and run by `komira_plan_stream`) and through the pinned
polars, and the two answers must be the same frame (polars_oracle.py says how
they are compared, and over which files). The programs cover to_lowercase,
to_uppercase, len_chars, starts_with, ends_with and a literal contains, over
strings with nulls, and a literal contains as a filter.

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
]

if __name__ == "__main__":
    polars_oracle.main(sys.argv[1:], "string_functions", cases=CASES)
