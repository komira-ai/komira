"""(polars, cast) of the surface capability matrix: komira.pl answers as polars does.

Each program, written once for both modules, runs through komira.pl (its frame
encoded as a plan and run by `komira_plan_stream`) and through the pinned
polars, and the two answers must be the same frame (polars_oracle.py says how
they are compared, and over which files). The programs cover cast of a float
to Int64 (strict=False), of an integer to Float32 and to String, and of a
UInt16 to Int32.

    test_cast.py --lib-dir <dir> --runtime-dir <dir>

`<dir>/libkomira/` is `//src/so:libkomira[runnable]`.
"""

import sys

import polars as pl

import polars_oracle

# (name, program, ordered): polars_oracle.py.
CASES = [
    (
        "casts",
        lambda P, lf, rf: lf.select(
            "id",
            P.col("y").cast(P.Int64 if P is pl else "int64", strict=False).alias("y_int"),
            P.col("x").cast(P.Float32 if P is pl else "float32").alias("x_f32"),
            P.col("u16").cast(P.Int32 if P is pl else "int32").alias("u16_i32"),
            P.col("x").cast(P.String if P is pl else "string").alias("x_str"),
        ),
        False,
    ),
]

if __name__ == "__main__":
    polars_oracle.main(sys.argv[1:], "cast", cases=CASES)
