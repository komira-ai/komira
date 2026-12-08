# How do I add days to a date or take the difference between dates?

Take the difference in days with `date_diff('day', a, b)` in SQL, and add days to a date by adding a `datetime.timedelta` to the date once the rows are Python values. The polars-shaped frame does both in the query: `(b - a).dt.total_days()` and `a + timedelta(days=7)`.

<!-- include example.py -->
```python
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
```

Output:

<!-- include expected_output.txt -->
```text
1 3 2024-02-06
2 3 2024-03-05
3 0 2024-03-12
4 4 2024-01-06
```

## Notes

- `date_diff('day', a, b)` counts the day boundaries crossed from `a` to `b`, so it is negative when `b` is before `a`; `'week'`, `'month'`, `'year'` and the units below a day work the same way, and `date_sub` counts complete units instead. Both take two dates or two timestamps, as columns or literals, and answer an integer (NULL when either is NULL). `datediff` is another spelling of `date_diff`.
- Adding days inside SQL works only for a constant: `DATE '2024-03-01' + INTERVAL '30' DAY` (units day, week, month, year) is folded to a date when the query is bound. Adding an interval to a date column is not supported yet (komira-ai/komira#2388): `probe_column_plus_interval.py` beside this page tries `order_date + INTERVAL '7' DAY` and must fail with the line in `probe_column_plus_interval.error.txt`. The day it runs, this page's check goes red, and the page and the catalogue status change with it. Until then, add the days in Python as above, or select the dates and shift them there.
- `date_add` is refused by name (it takes an interval), and there is no interval value in a query, so `date - date` giving an interval is not available: use `date_diff`.
- In the polars-shaped frame a date less a date is a duration, whose `.dt.total_days()` counts whole days, and a date plus a `timedelta` of whole days stays a date. The pandas-shaped frame (`komira.read_csv`) takes the difference the same way, `(df["ship_date"] - df["order_date"]).dt.days`, but a date plus a `timedelta` there is a timestamp at midnight, as pandas gives.

## Related

- How do I compute a rolling average? (rank 76, works)
- How do I compare each row with the previous row (lag, lead, change)? (rank 77, works)
- How do I group by month or week? (rank 80, works)
- How do I convert time zones? (rank 78, gap; no page yet)
