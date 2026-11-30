from pathlib import Path

import komira

Path("orders.csv").write_text(
    "order_id,region,amount\n"
    "1,east,120.5\n"
    "2,west,80.0\n"
    "3,east,45.25\n"
    "4,north,200.0\n"
    "5,west,150.5\n"
)

# groupby sorts the groups by their keys, as pandas does.
df = komira.read_csv("orders.csv")
totals = df.groupby("region").agg(total=("amount", "sum"))
for row in totals.materialize().to_arrow().to_pylist():
    print(row["region"], row["total"])
