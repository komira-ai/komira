# How do I parse strings into dates?

komira reads ISO text (`2026-09-15`) as a date when it reads the file. For any other format, the DataFrame parses the text with `komira.to_datetime(s, format=...)`; SQL cannot yet, so the SQL form parses with pyarrow first and gives komira the dates.

<!-- include example.py -->
```python
from datetime import date
from pathlib import Path

import pyarrow as pa
import pyarrow.compute as pc
import pyarrow.parquet as pq

import komira

# ISO text ("2026-09-15") is read as a date by the CSV reader itself.
Path("orders.csv").write_text(
    "id,shipped\n"
    "1,2026-09-15\n"
    "2,2026-10-01\n"
    "3,2026-12-31\n"
)
with komira.Session() as s:
    s.register_csv("orders", "orders.csv")
    result = s.sql(
        "SELECT id, shipped, month(shipped) AS month,"
        " date_diff('day', DATE '2026-09-01', shipped) AS days"
        " FROM orders WHERE shipped >= DATE '2026-10-01' ORDER BY id"
    ).to_arrow()
    print(result.schema.field("shipped").type)
    print(result.to_pylist())

# The same with the DataFrame: a date column less a date is a duration, and
# .dt.days counts its days. The rows equal the SQL rows above.
with komira.Session() as s:
    df = komira.read_csv("orders.csv", session=s)
    df = df[df["shipped"] >= date(2026, 10, 1)]
    df["month"] = df["shipped"].dt.month
    df["days"] = (df["shipped"] - date(2026, 9, 1)).dt.days
    assert df.sort_values("id").materialize().to_arrow().to_pylist() == result.to_pylist()

# Any other format: parse the text with pyarrow, then give komira the dates.
text = pa.table({"id": [1, 2, 3], "shipped": ["09/15/2026", "10/20/2026", "12/31/2026"]})
parsed = pc.strptime(text["shipped"], format="%m/%d/%Y", unit="s").cast(pa.date32())
pq.write_table(text.set_column(1, "shipped", parsed), "us_orders.parquet")
with komira.Session() as s:
    s.register_parquet("us_orders", "us_orders.parquet")
    result = s.sql(
        "SELECT id, shipped, year(shipped) AS year FROM us_orders"
        " WHERE shipped < DATE '2026-12-01' ORDER BY id"
    ).to_arrow()
    print(result.schema.field("shipped").type)
    print(result.to_pylist())

# The DataFrame parses the text itself: komira.to_datetime reads it by the
# format, and .dt.date keeps the day. The rows equal the SQL rows above.
pq.write_table(text, "us_text.parquet")
with komira.Session() as s:
    df = komira.read_parquet("us_text.parquet", session=s)
    df["shipped"] = komira.to_datetime(df["shipped"], format="%m/%d/%Y").dt.date
    df["year"] = df["shipped"].dt.year
    df = df[df["shipped"] < date(2026, 12, 1)]
    assert df.sort_values("id").materialize().to_arrow().to_pylist() == result.to_pylist()
```

Output:

<!-- include expected_output.txt -->
```text
date32[day]
[{'id': 2, 'shipped': datetime.date(2026, 10, 1), 'month': 10, 'days': 30}, {'id': 3, 'shipped': datetime.date(2026, 12, 31), 'month': 12, 'days': 121}]
date32[day]
[{'id': 1, 'shipped': datetime.date(2026, 9, 15), 'year': 2026}, {'id': 2, 'shipped': datetime.date(2026, 10, 20), 'year': 2026}]
```

## Notes

- `register_csv` types a column of `YYYY-MM-DD` values as a date (`date32`), so `year`, `month`, `date_diff` and comparisons with `DATE '...'` work on it with no parsing step.
- komira's SQL cannot parse text itself yet: `CAST(<text> AS DATE)` and `CAST(<text> AS TIMESTAMP)` are refused by name, and so is `strptime` (komira-ai/komira#2366). `probe_cast_date.py` and `probe_strptime.py` beside this page try both and must fail with the lines of their `.error.txt` files. The day one runs, this page's check goes red, and the page and the catalogue status change with it.
- The program parses with `pyarrow.compute.strptime` (a format of `%` directives, as in Python), casts the result to a date, and writes Parquet for komira to read. A value that does not match the format raises in pyarrow, so a bad row is found before komira sees it.
- The DataFrame form reads the text with `komira.to_datetime(s, format="%m/%d/%Y")`, as pandas does, and `.dt.date` keeps the day. A value that does not match the format, or names a day that does not exist, fails the query; `errors="coerce"` makes it a missing value instead. A date column less a date is a duration, and `.dt.days` counts its days, as `date_diff('day', ...)` does. In the polars-shaped frame the same reads are `pl.col("shipped").str.to_date("%m/%d/%Y")` and `.dt.total_days()`.

## Related

- [How do I change a column's data type?](../12-change-column-data-type/page.md) (rank 12, works)
- [How do I extract year, month and weekday from a date column?](../39-extract-year-month-weekday-date-column/page.md) (rank 39, partial)
- How do I add days to a date or take the difference between dates? (rank 79, partial; no page yet)
- How do I filter rows by a date range? (rank 83, works; no page yet)
