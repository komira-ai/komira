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

# SQL: bind the file to a name, or name it in the query.
with komira.Session() as s:
    s.add_sql_binding("people", komira.files("people.parquet"))
    print(s.sql("SELECT * FROM people ORDER BY id").to_arrow().to_pylist())
    print(s.sql("SELECT name FROM read_parquet('people.parquet') ORDER BY name").to_arrow().to_pylist())
    print(s.sql("SELECT count(*) AS n FROM 'people.parquet'").to_arrow().to_pylist())

# pandas-shaped: komira.read_parquet reads the schema from the file's footer
# now and the rows when the frame runs.
df = komira.read_parquet(Path("people.parquet"))
print(df.columns)
print(df.dtypes["id"], df.dtypes["name"], df.dtypes["score"])
print(df[["id", "name"]].sort_values("id").materialize().to_arrow().to_pylist())

# polars-shaped: scan_parquet is lazy; collect() runs it.
lf = kpl.scan_parquet("people.parquet")
print(lf.select("id", "score").sort("id").collect().to_arrow().to_pylist())

# A komira.files source goes to the same readers: the file is bound on the
# session under a name of its own, and the frame's plan holds that name.
df = komira.read_parquet(komira.files("people.parquet"))
print(df[["id", "name"]].sort_values("id").materialize().to_arrow().to_pylist())
lf = kpl.scan_parquet(komira.files("people.parquet"))
print(lf.select("id", "score").sort("id").collect().to_arrow().to_pylist())
