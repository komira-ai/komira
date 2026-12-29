from pathlib import Path

import komira
import komira.pl as pl

Path("scores.csv").write_text(
    "id,name,score\n"
    "1,Ana,72\n"
    "2,Bo,95\n"
    "3,Cy,60\n"
    "4,Di,88\n"
    "5,Ed,79\n"
    "6,Flo,91\n"
)

# pandas-shaped: sort first, then head(n). A descending sort turns first into last.
scores = komira.read_csv("scores.csv")
print(scores.sort_values("score", ascending=False).head(3).materialize().to_arrow().to_pylist())
print(scores.sort_values("id", ascending=False).head(2).materialize().to_arrow().to_pylist())

# tail(n) keeps the sort's order.
df = scores.sort_values("id")
print(df.head(2).materialize().to_arrow().to_pylist())
print(df.tail(2).materialize().to_arrow().to_pylist())

# polars-shaped: the same verbs on a lazy frame.
lf = pl.scan_csv("scores.csv").sort("score", descending=True)
print(lf.head(3).collect().to_arrow().to_pylist())
