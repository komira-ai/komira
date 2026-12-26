from pathlib import Path

import komira
import komira.pl as kpl

# An empty field reads as a missing value.
Path("items.csv").write_text(
    "id,region,score\n"
    "1,east,9\n"
    "2,west,7\n"
    "3,east,\n"
    "4,north,5\n"
    "5,west,8\n"
)

# pandas-shaped: len(df) needs a query to run, so count with an aggregate.
# "size" counts rows; "count" counts the rows where the column is not missing.
df = komira.read_csv("items.csv")
print(df.agg(n=("id", "size"), scored=("score", "count")).materialize().to_arrow().to_pylist())

# "size" counts every row whichever column it names, missing values included.
print(df.agg(n=("score", "size")).materialize().to_arrow().to_pylist())

# Per group: one row per key with its count.
print(df.groupby("region").size().materialize().to_arrow().to_pylist())

# polars-shaped: select(len()) is one row holding the count.
print(kpl.scan_csv("items.csv").select(kpl.len()).collect().to_arrow().to_pylist())
