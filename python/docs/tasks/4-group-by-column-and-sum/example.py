from pathlib import Path

import komira
import komira.pl as kpl

Path("orders.csv").write_text(
    "order_id,region,amount\n"
    "1,east,120.5\n"
    "2,west,80.0\n"
    "3,east,45.25\n"
    "4,north,200.0\n"
    "5,west,150.5\n"
)

# pandas-shaped: groupby sorts the groups by their keys, as pandas does.
# agg names the output column.
df = komira.read_csv("orders.csv")
named = df.groupby("region").agg(total=("amount", "sum"))
print(named.materialize().to_arrow().to_pylist())

# Without a name, the sum keeps the column's name.
print(df.groupby("region")["amount"].sum().materialize().to_arrow().to_pylist())

# polars-shaped: group_by has no row order, so sort the answer; alias names
# the output column.
lf = kpl.scan_csv("orders.csv")
named = lf.group_by("region").agg(kpl.col("amount").sum().alias("total")).sort("region")
print(named.collect().to_arrow().to_pylist())
by_region = lf.group_by("region").agg(kpl.col("amount").sum()).sort("region")
print(by_region.collect().to_arrow().to_pylist())
