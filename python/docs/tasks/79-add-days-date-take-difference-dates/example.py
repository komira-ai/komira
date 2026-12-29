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

# polars-shaped: a date less a date is a duration, and .dt.total_days() counts
# its whole days; a date plus a timedelta of whole days stays a date.
rows = (
    kpl.scan_csv("orders.csv")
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
for row in rows:
    print(row["id"], row["days"], row["week_on"])

# pandas-shaped: the difference of two date columns is a timedelta Series, and
# .dt.days gives its whole days. The counts equal the printed ones.
df = komira.read_csv("orders.csv")
df["days"] = (df["ship_date"] - df["order_date"]).dt.days
days = df.sort_values("id")[["id", "days"]].materialize().to_arrow().to_pylist()
assert days == [{"id": r["id"], "days": r["days"]} for r in rows]
