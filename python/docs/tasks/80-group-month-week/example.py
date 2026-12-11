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
