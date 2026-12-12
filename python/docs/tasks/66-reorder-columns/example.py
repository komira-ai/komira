from pathlib import Path

import komira
import komira.pl as pl

Path("orders.csv").write_text(
    "order_id,customer,amount\n"
    "1,Ana,120\n"
    "2,Bo,80\n"
    "3,Cy,200\n"
)

# pandas-shaped: index with the list of names in the order you want. Moving one
# column to the front keeps the others in their order.
df = komira.read_csv("orders.csv")
front = df[["amount"] + [c for c in df.columns if c != "amount"]]
print(front.columns)
print(front.sort_values("order_id").materialize().to_arrow().to_pylist()[0])

print(df.columns)
print(sorted(df.columns))
reordered = df[["amount", "customer", "order_id"]]
print(reordered.columns)
print(reordered.sort_values("order_id").materialize().to_arrow().to_pylist()[0])

# polars-shaped: select names the columns in order.
lazy = pl.scan_csv("orders.csv").select("customer", "amount", "order_id")
print(lazy.columns)
print(lazy.sort("order_id").collect().to_arrow().to_pylist()[0])
