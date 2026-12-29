from datetime import date, timedelta
from pathlib import Path

import komira

# An ISO date (YYYY-MM-DD) column reads as a DATE.
Path("orders.csv").write_text(
    "id,item,order_date,amount\n"
    "1,pen,2026-09-01,12\n"
    "2,ink,2026-09-03,30\n"
    "3,pad,2026-09-05,25\n"
    "4,pen,2026-09-07,12\n"
    "5,cap,2026-09-10,8\n"
    "6,ink,2026-09-12,30\n"
)

df = komira.read_csv("orders.csv")

# pandas-shaped: Series.between keeps both ends by default.
inside = df[df["order_date"].between(date(2026, 9, 3), date(2026, 9, 7))]
for row in inside[["id", "item", "order_date"]].sort_values("id").materialize().to_arrow().to_pylist():
    print(row)

# inclusive="left" is the half-open range: from a date up to, not including,
# seven days later.
start = date(2026, 9, 5)
week = df[df["order_date"].between(start, start + timedelta(days=7), inclusive="left")]
print([r["id"] for r in week[["id"]].sort_values("id").materialize().to_arrow().to_pylist()])

# Or compare the column with datetime.date values, joined with &.
print(df.dtypes["order_date"])
window = df[(df["order_date"] >= date(2026, 9, 3)) & (df["order_date"] < date(2026, 9, 10))]
print(window[["id", "item"]].sort_values("id").materialize().to_arrow().to_pylist())
