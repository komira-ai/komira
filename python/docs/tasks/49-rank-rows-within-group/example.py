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

# SQL: window functions over a partition. RANK leaves a gap after a tie,
# DENSE_RANK does not, ROW_NUMBER numbers the rows without ties.
with komira.Session() as s:
    s.register_csv("sales", "sales.csv")
    over = "OVER (PARTITION BY region ORDER BY amount DESC"
    sql = (
        "SELECT region, rep, amount,"
        f" RANK() {over}) AS rnk,"
        f" DENSE_RANK() {over}) AS dense,"
        f" ROW_NUMBER() {over}, rep) AS rn"
        " FROM sales ORDER BY region, rn"
    )
    sql_rows = s.sql(sql).to_arrow().to_pylist()
    for row in sql_rows:
        print(row)

# pandas-shaped: groupby(...).rank, with the tie method named.
df = komira.read_csv("sales.csv")
df["rnk"] = df.groupby("region")["amount"].rank(method="min", ascending=False)
df["dense"] = df.groupby("region")["amount"].rank(method="dense", ascending=False)
out = df.sort_values(["region", "rep"]).materialize().to_arrow()
for row in out.to_pylist():
    print(row)

# The other tie methods. On a frame sorted by region, amount and rep,
# method="first" is ROW_NUMBER with rep breaking the tie; "max" gives tied rows
# the highest rank, pandas' default "average" the mean of the two, and
# pct=True divides the rank by the number of values in the group.
ranked = komira.read_csv("sales.csv").sort_values(["region", "amount", "rep"], ascending=[True, False, True])
ranked["rn"] = ranked.groupby("region")["amount"].rank(method="first", ascending=False)
ranked["top"] = ranked.groupby("region")["amount"].rank(method="max", ascending=False)
ranked["mean"] = ranked.groupby("region")["amount"].rank(ascending=False)
ranked["pct"] = ranked.groupby("region")["amount"].rank(method="min", ascending=False, pct=True)
rows = ranked.materialize().to_arrow().to_pylist()
assert [r["rn"] for r in rows] == [r["rn"] for r in sql_rows]
assert [r["top"] for r in rows] == [2.0, 2.0, 3.0, 1.0, 2.0]
assert [r["mean"] for r in rows] == [1.5, 1.5, 3.0, 1.0, 2.0]
assert [r["pct"] for r in rows] == [1 / 3, 1 / 3, 1.0, 0.5, 1.0]

# polars-shaped: rank("ordinal") over each region of the sorted frame.
lf = pl.scan_csv("sales.csv").sort(["region", "amount", "rep"], descending=[False, True, False])
lf = lf.with_columns(pl.col("amount").rank("ordinal", descending=True).over("region").alias("rn"))
assert [r["rn"] for r in lf.collect().to_arrow().to_pylist()] == [r["rn"] for r in sql_rows]
