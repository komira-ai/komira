# How do I group by month or week?

On a polars-shaped frame, cut the date down with `col("order_date").dt.truncate("1mo")` or `.dt.truncate("1w")`, group by that and sort it; on a pandas-shaped frame, add `.dt.year` and `.dt.month` as columns and group by them.

<!-- include example.py -->
```python
from pathlib import Path

import komira
import komira.pl as kpl

Path("orders.csv").write_text(
    "order_id,order_date,amount\n"
    "1,2024-01-03,10\n"
    "2,2024-01-15,20\n"
    "3,2024-01-16,5\n"
    "4,2024-02-05,40\n"
    "5,2024-02-07,15\n"
    "6,2024-02-29,30\n"
)

# polars-shaped: dt.truncate cuts a date down to the first day of its month or
# week (a week starts on Monday), and sort orders the periods by date.
lf = kpl.scan_csv("orders.csv")
by_month = (
    lf.with_columns(kpl.col("order_date").dt.truncate("1mo").alias("month_start"))
    .group_by("month_start")
    .agg(kpl.len().alias("n"))
    .sort("month_start")
)
print(by_month.collect().to_arrow().to_pylist())

by_week = (
    lf.with_columns(kpl.col("order_date").dt.truncate("1w").alias("week_start"))
    .group_by("week_start")
    .agg(kpl.len().alias("n"))
    .sort("week_start")
)
print(by_week.collect().to_arrow().to_pylist())

# pandas-shaped: add the year and the month as columns, then group by them.
df = komira.read_csv("orders.csv")
df = df.assign(year=df["order_date"].dt.year, month=df["order_date"].dt.month)
print(df.groupby(["year", "month"]).size().materialize().to_arrow().to_pylist())
```

Output:

<!-- include expected_output.txt -->
```text
[{'month_start': datetime.date(2024, 1, 1), 'n': 3}, {'month_start': datetime.date(2024, 2, 1), 'n': 3}]
[{'week_start': datetime.date(2024, 1, 1), 'n': 1}, {'week_start': datetime.date(2024, 1, 15), 'n': 2}, {'week_start': datetime.date(2024, 2, 5), 'n': 2}, {'week_start': datetime.date(2024, 2, 26), 'n': 1}]
[{'year': 2024, 'month': 1, 'size': 3}, {'year': 2024, 'month': 2, 'size': 3}]
```

## Notes

- `dt.truncate` of a date is a date: the first day of the month, or the Monday that starts the week (ISO weeks). `dt.truncate` of a timestamp stays a timestamp, cut to the start of the unit (midnight of the first day for month and week).
- `dt.truncate` takes `"1d"`, `"1w"` and `"1mo"`; a multiple such as `"2w"` or another unit is refused by name. `group_by_dynamic("order_date", every="1mo")` groups by the same cut, under the column's own name.
- A polars-shaped `group_by` takes column names, so the cut date is added with `with_columns(...alias(...))` first. It promises no row order, so the answer is sorted with `.sort(...)`.
- The pandas-shaped frame has no `.dt.week` and no `.dt.to_period`: group by `.dt.year` and `.dt.month` as above, or bucket the rows by week or month with `df.resample("W", on="sold_on")` or `df.resample("MS", on="sold_on")` (pandas labels a week by its Sunday; see [rank 38](../38-resample-time-series-daily-weekly-monthly/page.md)).
- A pandas-shaped `groupby` sorts by its keys.

## Related

- How do I compute a rolling average? (rank 76, works)
- How do I compare each row with the previous row (lag, lead, change)? (rank 77, works)
- How do I add days to a date or take the difference between dates? (rank 79, partial)
