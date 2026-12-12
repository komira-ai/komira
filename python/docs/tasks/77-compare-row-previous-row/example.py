from pathlib import Path

import komira
import komira.pl as kpl

# Daily sales, one row per step t.
Path("sales.csv").write_text("t,sales\n1,10\n2,13\n3,13\n4,9\n")

# polars-shaped: sort the frame, then shift(1) looks at the previous row,
# shift(-1) at the next one and diff() is the change from the previous row.
# Where there is no such row the value is None; diff keeps the int type.
lf = kpl.scan_csv("sales.csv").sort("t").with_columns(
    kpl.col("sales").shift(1).alias("prev"),
    kpl.col("sales").shift(-1).alias("nxt"),
    kpl.col("sales").diff().alias("change"),
)
for row in lf.collect().to_arrow().to_pylist():
    print(row)

# pandas-shaped: the same on a sorted frame; diff and pct_change answer floats, as pandas.
df = komira.read_csv("sales.csv").sort_values("t")
changes = df.assign(
    prev=df["sales"].shift(1),
    nxt=df["sales"].shift(-1),
    change=df["sales"].diff(),
    pct=df["sales"].pct_change(),
)
for row in changes.materialize().to_arrow().to_pylist():
    row["pct"] = None if row["pct"] is None else round(row["pct"], 4)
    print(row)

# polars-shaped again, without the next row: the same shift and diff.
lf = kpl.scan_csv("sales.csv").sort("t").with_columns(
    kpl.col("sales").shift(1).alias("prev"),
    kpl.col("sales").diff().alias("change"),
)
for row in lf.collect().to_arrow().to_pylist():
    print(row)
