from pathlib import Path

import komira
import komira.pl as kpl

# Orders 10-12 have a customer. Order 13 has none: customer 4 is not listed.
# Both files have a city column.
Path("customers.csv").write_text(
    "customer_id,name,city\n"
    "1,Ana,Oslo\n"
    "2,Bo,Lima\n"
    "3,Cy,Rome\n"
)
Path("orders.csv").write_text(
    "order_id,customer_id,amount,city\n"
    "10,1,120,Oslo\n"
    "11,2,80,Bergen\n"
    "12,1,45,Oslo\n"
    "13,4,200,Rome\n"
)

# pandas-shaped: merge keeps the rows that match (an inner join); how="left"
# keeps every order and gives None where no customer matches.
orders = komira.read_csv("orders.csv")
customers = komira.read_csv("customers.csv")
pick = ["order_id", "name", "amount"]

# A join has no row order: sort before you print.
inner = orders.merge(customers, on="customer_id", how="inner")
print(inner[pick].sort_values("order_id").materialize().to_arrow().to_pylist())
left = orders.merge(customers, on="customer_id", how="left")
print(left[["order_id", "name"]].sort_values("order_id").materialize().to_arrow().to_pylist())

# A name both frames have besides the key is suffixed, _x and _y unless you
# say otherwise.
print(orders.merge(customers, on="customer_id").columns)
joined = orders.merge(customers, on="customer_id", suffixes=("_order", "_customer"))
print(joined.columns)
print(joined[pick].sort_values("order_id").materialize().to_arrow().to_pylist())

kept = orders.merge(customers, on="customer_id", how="left")
print(kept[pick].sort_values("order_id").materialize().to_arrow().to_pylist())

# polars-shaped: join(other, on=..., how=...).
lf = kpl.scan_csv("orders.csv").join(kpl.scan_csv("customers.csv"), on="customer_id", how="left")
print(lf.select("order_id", "name").sort("order_id").collect().to_arrow().to_pylist())
