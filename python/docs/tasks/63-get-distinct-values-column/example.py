from pathlib import Path

import komira
import komira.pl as pl

Path("orders.csv").write_text(
    "order_id,customer,region\n"
    "1,Ana,east\n"
    "2,Bo,west\n"
    "3,Ana,east\n"
    "4,Cy,north\n"
    "5,Bo,west\n"
)

# pandas-shaped: keep the column, drop its duplicate rows, sort for a stable order.
df = komira.read_csv("orders.csv")
regions = df[["region"]].drop_duplicates()
print(regions.sort_values("region").materialize().to_arrow().to_pylist())
print(df.agg(regions=("region", "nunique")).materialize().to_arrow().to_pylist())

# Or keep one whole row per value, then the column; and count the distinct rows.
one_each = df.drop_duplicates(subset=["region"])[["region"]]
print(one_each.sort_values("region").materialize().to_arrow().to_pylist())
print(regions.agg(regions=("region", "size")).materialize().to_arrow().to_pylist())

# polars-shaped: unique and n_unique.
lf = pl.scan_csv("orders.csv")
print(lf.select("region").unique().sort("region").collect().to_arrow().to_pylist())
print(lf.select(pl.col("region").n_unique().alias("regions")).collect().to_arrow().to_pylist())
