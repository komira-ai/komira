from datetime import timedelta
from pathlib import Path

import komira
import komira.pl as kpl

# Orders with the day each was placed and the day it shipped. A column of
# YYYY-MM-DD values is read as a date.
Path("orders.csv").write_text(
    "id,order_date,ship_date\n"
    "1,2024-01-30,2024-02-02\n"
    "2,2024-02-27,2024-03-01\n"
    "3,2024-03-05,2024-03-05\n"
    "4,2023-12-30,2024-01-03\n"
)

# date_diff('day', a, b) is the number of days from a to b, as an integer.
with komira.Session() as s:
    s.register_csv("orders", "orders.csv")
    rows = s.sql(
        "SELECT id, order_date, date_diff('day', order_date, ship_date) AS days"
        " FROM orders ORDER BY id"
    ).to_arrow().to_pylist()

# The rows are Python values, so a date plus a timedelta is a date a week on.
for row in rows:
    print(row["id"], row["days"], row["order_date"] + timedelta(days=7))

# The same with the polars-shaped frame: a date less a date is a duration of
# whole days, and a date plus a timedelta stays a date. The values equal the
# printed ones.
with komira.Session() as s:
    frame = (
        kpl.scan_csv("orders.csv", session=s)
        .select(
            kpl.col("id"),
            (kpl.col("ship_date") - kpl.col("order_date")).dt.total_days().alias("days"),
            (kpl.col("order_date") + timedelta(days=7)).alias("week_on"),
        )
        .sort("id")
        .collect()
        .to_arrow()
        .to_pylist()
    )
assert frame == [
    {"id": r["id"], "days": r["days"], "week_on": r["order_date"] + timedelta(days=7)} for r in rows
]
