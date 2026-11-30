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

# GROUP BY the column, sum() the other, ORDER BY to fix the row order.
with komira.Session() as s:
    s.register_csv("orders", "orders.csv")
    totals = s.sql(
        "SELECT region, sum(amount) AS total FROM orders"
        " GROUP BY region ORDER BY region"
    )
    for row in totals.to_arrow().to_pylist():
        print(row["region"], row["total"])
