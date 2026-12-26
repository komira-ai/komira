from pathlib import Path

import komira
from komira import pl

Path("sales.csv").write_text(
    "rep,region,amount\n"
    "ana,north,100\n"
    "bo,north,100\n"
    "cy,north,70\n"
    "di,south,90\n"
    "ed,south,40\n"
)

# polars-shaped: rank(...).over(region). "min" leaves a gap after a tie,
# "dense" does not, and "ordinal" numbers the rows of the sorted frame without
# ties, rep breaking the tie. The ranks are integers.
amount = pl.col("amount")
lf = pl.scan_csv("sales.csv").sort(["region", "amount", "rep"], descending=[False, True, False])
lf = lf.select(
    "region",
    "rep",
    "amount",
    amount.rank("min", descending=True).over("region").alias("rnk"),
    amount.rank("dense", descending=True).over("region").alias("dense"),
    amount.rank("ordinal", descending=True).over("region").alias("rn"),
)
polars_rows = lf.sort(["region", "rn"]).collect().to_arrow().to_pylist()
for row in polars_rows:
    print(row)

# pandas-shaped: groupby(...).rank, with the tie method named.
df = komira.read_csv("sales.csv")
df["rnk"] = df.groupby("region")["amount"].rank(method="min", ascending=False)
df["dense"] = df.groupby("region")["amount"].rank(method="dense", ascending=False)
out = df.sort_values(["region", "rep"]).materialize().to_arrow()
for row in out.to_pylist():
    print(row)

# The other tie methods. On a frame sorted by region, amount and rep,
# method="first" numbers the rows as "ordinal" does; "max" gives tied rows
# the highest rank, pandas' default "average" the mean of the two, and
# pct=True divides the rank by the number of values in the group.
ranked = komira.read_csv("sales.csv").sort_values(["region", "amount", "rep"], ascending=[True, False, True])
ranked["rn"] = ranked.groupby("region")["amount"].rank(method="first", ascending=False)
ranked["top"] = ranked.groupby("region")["amount"].rank(method="max", ascending=False)
ranked["mean"] = ranked.groupby("region")["amount"].rank(ascending=False)
ranked["pct"] = ranked.groupby("region")["amount"].rank(method="min", ascending=False, pct=True)
rows = ranked.materialize().to_arrow().to_pylist()
assert [r["rn"] for r in rows] == [r["rn"] for r in polars_rows]
assert [r["top"] for r in rows] == [2.0, 2.0, 3.0, 1.0, 2.0]
assert [r["mean"] for r in rows] == [1.5, 1.5, 3.0, 1.0, 2.0]
assert [r["pct"] for r in rows] == [1 / 3, 1 / 3, 1.0, 0.5, 1.0]
