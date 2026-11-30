from pathlib import Path

import komira.pl as kpl

Path("orders.csv").write_text(
    "order_id,region,amount\n"
    "1,east,120.5\n"
    "2,west,80.0\n"
    "3,east,45.25\n"
    "4,north,200.0\n"
    "5,west,150.5\n"
)

# group_by has no row order, so sort the answer.
lf = kpl.scan_csv("orders.csv")
totals = lf.group_by("region").agg(kpl.col("amount").sum()).sort("region")
for row in totals.collect().to_arrow().to_pylist():
    print(row["region"], row["amount"])
