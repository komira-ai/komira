from pathlib import Path

import pyarrow as pa
import pyarrow.parquet as pq

import komira
import komira.pl as kpl

# A small Parquet file to read: a null in the file reads as NULL.
pq.write_table(
    pa.table(
        {
            "id": [3, 1, 2],
            "name": ["Cy", "Ana", "Bo"],
            "score": [None, 9.5, 7.0],
        }
    ),
    "people.parquet",
)

# pandas-shaped: komira.read_parquet reads the schema from the file's footer
# now and the rows when the frame runs.
df = komira.read_parquet(Path("people.parquet"))
print(df.sort_values("id").materialize().to_arrow().to_pylist())
print(df[["name"]].sort_values("name").materialize().to_arrow().to_pylist())

# polars-shaped: scan_parquet is lazy; collect() runs it. select(len()) is one
# row holding the count.
lf = kpl.scan_parquet("people.parquet")
print(lf.select(kpl.len().alias("n")).collect().to_arrow().to_pylist())

# The columns and their types come from the footer, before any row is read.
print(df.columns)
print(df.dtypes["id"], df.dtypes["name"], df.dtypes["score"])
print(df[["id", "name"]].sort_values("id").materialize().to_arrow().to_pylist())
print(lf.select("id", "score").sort("id").collect().to_arrow().to_pylist())

# A komira.files source goes to the same readers: the file is bound on the
# session under a name of its own, and the frame's plan holds that name.
df = komira.read_parquet(komira.files("people.parquet"))
print(df[["id", "name"]].sort_values("id").materialize().to_arrow().to_pylist())
lf = kpl.scan_parquet(komira.files("people.parquet"))
print(lf.select("id", "score").sort("id").collect().to_arrow().to_pylist())
