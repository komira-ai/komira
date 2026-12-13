from pathlib import Path

import komira
import komira.pl as kpl

Path("sales.csv").write_text(
    "day_no,sales\n"
    "1,10\n"
    "2,20\n"
    "3,60\n"
    "4,40\n"
    "5,50\n"
)

# pandas-shaped: sort the frame, then rolling(3, min_periods=1).mean() of a
# column averages the row and the two before it; the first rows average over
# the rows there are.
df = komira.read_csv("sales.csv").sort_values("day_no")
early = df.assign(avg3=df["sales"].rolling(3, min_periods=1).mean())
print(early.materialize().to_arrow().to_pylist())

# rolling(3).mean() gives a missing value until three rows are there.
full = df.assign(avg3=df["sales"].rolling(3).mean())
print(full.materialize().to_arrow().column("avg3").to_pylist())

# polars-shaped: rolling_mean reads the frame's sort; min_samples=1 answers
# from the first row, as min_periods=1 does.
lf = kpl.scan_csv("sales.csv").sort("day_no").with_columns(
    kpl.col("sales").rolling_mean(3, min_samples=1).alias("avg3")
)
print(lf.collect().to_arrow().to_pylist())
