from pathlib import Path

import komira
import komira.pl as pl

Path("customers.csv").write_text("id,name\n1,Ana\n2,Bo\n3,Cy\n4,Di\n")
Path("orders.csv").write_text("order_id,customer_id\n10,1\n11,1\n12,3\n")

customers = komira.read_csv("customers.csv")
orders = komira.read_csv("orders.csv")

# pandas-shaped: a left merge, then keep the rows whose key found no partner.
matched = customers.merge(orders, left_on="id", right_on="customer_id", how="left")
idle = matched[matched["customer_id"].isna()][["id", "name"]]
print(idle.sort_values("id").materialize().to_arrow().to_pylist())

# ~isin with a column of the other frame is an anti join too.
idle = customers[~customers["id"].isin(orders["customer_id"])]
print(idle.sort_values("id").materialize().to_arrow().to_pylist())

# polars-shaped: join(how="anti").
lf = pl.scan_csv("customers.csv").join(
    pl.scan_csv("orders.csv"), left_on="id", right_on="customer_id", how="anti"
)
print(lf.sort("id").collect().to_arrow().to_pylist())
