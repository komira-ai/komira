from pathlib import Path

import komira
import komira.pl as pl

Path("orders.csv").write_text(
    "order_id,customer,amount\n"
    "1,Ana,120\n"
    "2,Bo,40\n"
    "3,Ana,75\n"
    "4,Cy,200\n"
)

# pandas-shaped: to_parquet runs the frame once and writes its rows to one
# Parquet file, in the frame's order.
df = komira.read_csv("orders.csv")
big = df[df["amount"] >= 75].sort_values("order_id")[["order_id", "customer", "amount"]]
big.to_parquet("big_orders.parquet")

# Read the file back to check it: its row count, and its rows.
back = komira.read_parquet("big_orders.parquet")
written = back.agg(n=("order_id", "size")).materialize().to_arrow()
print("rows written:", written.column("n").to_pylist()[0])
print(back.sort_values("order_id").materialize().to_arrow().to_pylist())
print(back.groupby("customer").agg(total=("amount", "sum")).sort_values("customer").materialize().to_arrow().to_pylist())

# The polars-shaped frame writes its own rows with sink_parquet, zstd by default.
pl.scan_parquet("big_orders.parquet").filter(pl.col("customer") == "Ana").sink_parquet("ana.parquet")
print(pl.scan_parquet("ana.parquet").sort("order_id").collect().to_arrow().to_pylist())
