from pathlib import Path

import komira

Path("customers.csv").write_text(
    "customer_id,name\n"
    "1,Ana\n"
    "2,Bo\n"
    "3,Cy\n"
)
Path("orders.csv").write_text(
    "order_id,customer_id,amount\n"
    "10,1,120\n"
    "11,1,45\n"
    "12,3,200\n"
    "13,9,70\n"
)

# pandas-shaped: merge with how="left" keeps every customer; Bo has no order,
# so Bo's order columns are missing.
customers = komira.read_csv("customers.csv")
orders = komira.read_csv("orders.csv")
merged = customers.merge(orders, on="customer_id", how="left")
joined = merged.sort_values(["name", "order_id"])[["name", "order_id", "amount"]]
print(joined.materialize().to_arrow().to_pylist())

# Only the unmatched rows: customers whose order columns are missing.
unmatched = merged[merged["order_id"].isna()][["name"]]
print(unmatched.sort_values("name").materialize().to_arrow().to_pylist())

# count skips missing values, so an unmatched customer counts 0.
counts = merged.groupby("name").agg(n_orders=("order_id", "count"))
print(counts.materialize().to_arrow().to_pylist())

# The whole left join, every column, sorted by the key.
print(merged.sort_values(["customer_id", "order_id"]).materialize().to_arrow().to_pylist())

# The customers with no order: keep the rows whose key is not in the other frame.
no_orders = customers[~customers["customer_id"].isin(orders["customer_id"])]
print(no_orders[["name"]].materialize().to_arrow().to_pylist())
