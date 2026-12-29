from pathlib import Path

import komira
import komira.pl as kpl

Path("orders.csv").write_text(
    "order_id,customer,region,amount,note\n"
    "1,Ana,east,120,gift\n"
    "2,Bo,west,80,rush\n"
    "3,Cy,north,200,gift\n"
)

# pandas-shaped: a list of names selects those columns, in that order.
df = komira.read_csv("orders.csv")
kept = df[["order_id", "customer", "amount"]]
print(kept.sort_values("order_id").materialize().to_arrow().to_pylist())

# polars-shaped: select takes names or column expressions.
lf = kpl.scan_csv("orders.csv")
chosen = lf.select(kpl.col("order_id"), kpl.col("customer"), kpl.col("amount"))
print(chosen.sort("order_id").collect().to_arrow().to_pylist())

# columns lists the names; drop removes the columns you name.
print(df.columns)
picked = df[["order_id", "customer"]]
print(picked.sort_values("order_id").materialize().to_arrow().to_pylist())
dropped = df.drop(columns=["region", "note"])
print(dropped.columns)
print(dropped.sort_values("order_id").materialize().to_arrow().to_pylist())
print(df.drop(["note"], axis=1).columns)

# polars-shaped: select keeps columns, drop removes them.
print(lf.select("order_id", "customer").sort("order_id").collect().to_arrow().to_pylist())
print(lf.drop("region", "note").sort("order_id").collect().to_arrow().to_pylist())
