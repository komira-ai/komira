from pathlib import Path

import komira
import komira.pl as pl

Path("orders.csv").write_text(
    "order_id,customer,amount\n"
    "1,Ana,120\n"
    "2,Bo,80\n"
    "3,Cy,45\n"
    "4,Ana,200\n"
    "5,Bo,\n"
)

# pandas-shaped: Series.case_when takes (condition, value) pairs; the first that
# holds wins, and a row no condition holds for keeps the Series' own value, so
# the column starts as "small". A missing amount makes no comparison true, so
# the isna pair is what names it.
df = komira.read_csv("orders.csv").assign(size="small")
amount = df["amount"]
size_col = df["size"].case_when([
    (amount >= 100, "large"),
    (amount >= 50, "medium"),
    (amount.isna(), "unknown"),
])
frame_rows = df.assign(size=size_col).sort_values("order_id")[["order_id", "amount", "size"]]
for row in frame_rows.materialize().to_arrow().to_pylist():
    print(row)

# polars-shaped: when(...).then(...), more .when(...).then(...), then
# .otherwise(...), inside with_columns. With no branch for a missing amount,
# order 5 falls through to "small".
amount = pl.col("amount")
size = (
    pl.when(amount >= 100).then(pl.lit("large"))
    .when(amount >= 50).then(pl.lit("medium"))
    .otherwise(pl.lit("small"))
)
lazy = pl.scan_csv("orders.csv").with_columns(size.alias("size"))
for row in lazy.sort("order_id").select("order_id", "amount", "size").collect().to_arrow().to_pylist():
    print(row)
