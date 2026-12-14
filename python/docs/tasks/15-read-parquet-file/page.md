# How do I read a Parquet file?

Bind the file to a SQL name with `Session.add_sql_binding` and `komira.files` (or name it in SQL with `read_parquet('file')`), or read it as a pandas-shaped frame with `komira.read_parquet`, or as a lazy polars-shaped frame with `komira.pl.scan_parquet`.

<!-- include example.py -->
```python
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
```

Output:

<!-- include expected_output.txt -->
```text
[{'id': 1, 'name': 'Ana', 'score': 9.5}, {'id': 2, 'name': 'Bo', 'score': 7.0}, {'id': 3, 'name': 'Cy', 'score': None}]
[{'name': 'Ana'}, {'name': 'Bo'}, {'name': 'Cy'}]
[{'n': 3}]
['id', 'name', 'score']
int64 string float64
[{'id': 1, 'name': 'Ana'}, {'id': 2, 'name': 'Bo'}, {'id': 3, 'name': 'Cy'}]
[{'id': 1, 'score': 9.5}, {'id': 2, 'score': 7.0}, {'id': 3, 'score': None}]
[{'id': 1, 'name': 'Ana'}, {'id': 2, 'name': 'Bo'}, {'id': 3, 'name': 'Cy'}]
[{'id': 1, 'score': 9.5}, {'id': 2, 'score': 7.0}, {'id': 3, 'score': None}]
```

## Notes

- The file's footer gives the column names and types when you bind or read it, so a missing or unreadable file fails there; the rows are read when a query or frame runs.
- A null in the file reads as NULL (`None` in Python).
- In SQL, `FROM read_parquet('file')` and `FROM 'file.parquet'` both work without binding; `parquet_scan(...)` is not supported.
- `komira.read_parquet` takes a path or a `komira.files` source, and `session`, only: there is no `columns=` argument, so select columns on the frame afterwards (`df[["id", "name"]]`) as the example does.
- `komira.pl.scan_parquet` is lazy; there is no eager `komira.pl.read_parquet`, so call `.collect()`.
- A `komira.files` source goes to `komira.read_parquet` and `komira.pl.scan_parquet` as well (the last two legs of the example): the file is bound on the session under a name of its own (`#frame-source-1`, `#frame-source-2`, ...), and the frame's plan holds that name, the file's path and its schema. `komira.files` takes an object-store location the same way: Parquet objects of `s3://`, Google Cloud Storage and Azure Blob are read through it (rank 31 and rank 93); `https://` is komira-ai/komira#2345, and a URL written in the SQL is komira-ai/komira#2337. A string URL given to a reader is still refused.

## Related

- [How do I read a CSV file?](../1-read-csv-file/page.md) (rank 1, works)
- [How do I read a JSON file and write the records to a database?](../22-read-json-file-write-records-database/page.md) (rank 22, partial)
- [How do I read many files matching a pattern into one table?](../19-read-many-files-matching-pattern-table/page.md) (rank 19, partial)
- [How do I look at the first rows, row count and columns of a dataset?](../5-look-at-first-rows-and-columns/page.md) (rank 5, works)
