from datetime import date
from pathlib import Path

import pyarrow as pa
import pyarrow.parquet as pq

import komira

# ISO text ("2026-09-15") is read as a date by the CSV reader itself.
Path("orders.csv").write_text(
    "id,shipped\n"
    "1,2026-09-15\n"
    "2,2026-10-01\n"
    "3,2026-12-31\n"
)

# pandas-shaped: the date column compares with a date, .dt.month is its month,
# and a date column less a date is a duration, whose .dt.days counts its days.
df = komira.read_csv("orders.csv")
df = df[df["shipped"] >= date(2026, 10, 1)]
df["month"] = df["shipped"].dt.month
df["days"] = (df["shipped"] - date(2026, 9, 1)).dt.days
result = df.sort_values("id").materialize().to_arrow()
print(result.schema.field("shipped").type)
print(result.to_pylist())

# Any other format: the frame parses the text itself. komira.to_datetime reads
# it by the format, and .dt.date keeps the day.
text = pa.table({"id": [1, 2, 3], "shipped": ["09/15/2026", "10/20/2026", "12/31/2026"]})
pq.write_table(text, "us_text.parquet")
df = komira.read_parquet("us_text.parquet")
df["shipped"] = komira.to_datetime(df["shipped"], format="%m/%d/%Y").dt.date
df["year"] = df["shipped"].dt.year
df = df[df["shipped"] < date(2026, 12, 1)]
result = df.sort_values("id").materialize().to_arrow()
print(result.schema.field("shipped").type)
print(result.to_pylist())

# ISO text held as a string column: astype("date32[pyarrow]") reads it as a
# date, as pandas does.
pq.write_table(
    pa.table({"id": [1, 2], "shipped": ["2026-09-15", "2026-10-01"]}),
    "strings.parquet",
)
df = komira.read_parquet("strings.parquet")
typed = df.astype({"shipped": "date32[pyarrow]"}).sort_values("id").materialize().to_arrow()
print(typed.schema.field("shipped").type)
print(typed.to_pylist())
