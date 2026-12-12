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
