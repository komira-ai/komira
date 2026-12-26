from pathlib import Path

import komira
import komira.pl as kpl

Path("orders.csv").write_text(
    "order_id,customer,region,amount\n"
    "1,Ana,east,120\n"
    "2,Bo,west,80\n"
    "3,Ana,east,45\n"
    "4,Cy,north,200\n"
    "5,Bo,west,150\n"
)

# pandas-shaped: agg with "size" counts the rows of each group under the name
# you give; sort_values ranks the groups, most rows first and ties by name.
df = komira.read_csv("orders.csv")
per_region = df.groupby("region").agg(orders=("order_id", "size"))
print(per_region.sort_values(["orders", "region"], ascending=[False, True]).materialize().to_arrow().to_pylist())

# groupby(...).size() has the keys and a column named size.
print(df.groupby("region").size().materialize().to_arrow().to_pylist())

busiest = df.groupby("region").size().sort_values(["size", "region"], ascending=[False, True])
print(busiest.head(2).materialize().to_arrow().to_pylist())

# Two keys: one row per pair that occurs.
pairs = df.groupby(["region", "customer"]).size()
print(pairs.materialize().to_arrow().to_pylist())

# polars-shaped: group_by(...).len() has the keys and a column named len.
lf = kpl.scan_csv("orders.csv")
print(lf.group_by("region").len().sort("region").collect().to_arrow().to_pylist())
