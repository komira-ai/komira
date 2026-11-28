# How do I read a JSON file into a table?

Read a JSON file with `komira.read_json(path, lines=True)` for one object per line or `komira.read_json(path)` (`lines=False`) for one JSON array of records; in SQL, `read_json(path)` reads either (`format='auto'`, or `'array'` or `'newline_delimited'`), and a nested object is a struct column.

<!-- include example.py -->
```python
import json
from pathlib import Path

import komira
import komira.pl as pl

# A JSON Lines file: one flat object per line. A key a record lacks reads as NULL.
people = [
    {"id": 1, "name": "ana", "score": 9.5},
    {"id": 2, "name": "bo", "score": 7.0},
    {"id": 3, "name": "cy"},
]
Path("people.jsonl").write_text("".join(json.dumps(p) + "\n" for p in people))

# pandas-shaped: read_json(lines=True) is a plan; materialize() runs it.
df = komira.read_json("people.jsonl", lines=True)
print(df.sort_values("id").materialize().to_arrow().to_pylist())

# SQL: register the file as a table, then query it.
with komira.Session() as s:
    s.register_json("people", "people.jsonl")
    table = s.sql("SELECT id, name, score FROM people ORDER BY id").to_arrow()
    print(table.to_pylist())
    print(s.sql("SELECT count(*) AS n, max(score) AS best FROM people").to_arrow().to_pylist())

# polars-shaped: scan_ndjson is lazy; collect() runs it.
print(pl.scan_ndjson("people.jsonl").sort("id").collect().to_arrow().to_pylist())

# A file that is one JSON array of records, as pandas read_json reads by
# default: lines=False (the default) reads it, and so does SQL read_json.
Path("records.json").write_text(json.dumps(people, indent=1))
array_df = komira.read_json("records.json")
print(array_df.sort_values("id").materialize().to_arrow().to_pylist())
with komira.Session() as s:
    print(s.sql("SELECT id, name FROM read_json('records.json') ORDER BY id").to_arrow().to_pylist())

# A record's nested object is a STRUCT column; a missing field and a null or
# absent object read as NULL.
orders = [
    {"id": 1, "user": {"name": "ana", "age": 30}},
    {"id": 2, "user": {"name": "bo"}},
    {"id": 3, "user": None},
    {"id": 4},
]
Path("orders.jsonl").write_text("".join(json.dumps(o) + "\n" for o in orders))
table = komira.read_json("orders.jsonl", lines=True).materialize().to_arrow()
print(table.schema.field("user").type)
print(sorted(table.to_pylist(), key=lambda row: row["id"]))
```

Output:

<!-- include expected_output.txt -->
```text
[{'id': 1, 'name': 'ana', 'score': 9.5}, {'id': 2, 'name': 'bo', 'score': 7.0}, {'id': 3, 'name': 'cy', 'score': None}]
[{'id': 1, 'name': 'ana', 'score': 9.5}, {'id': 2, 'name': 'bo', 'score': 7.0}, {'id': 3, 'name': 'cy', 'score': None}]
[{'n': 3, 'best': 9.5}]
[{'id': 1, 'name': 'ana', 'score': 9.5}, {'id': 2, 'name': 'bo', 'score': 7.0}, {'id': 3, 'name': 'cy', 'score': None}]
[{'id': 1, 'name': 'ana', 'score': 9.5}, {'id': 2, 'name': 'bo', 'score': 7.0}, {'id': 3, 'name': 'cy', 'score': None}]
[{'id': 1, 'name': 'ana'}, {'id': 2, 'name': 'bo'}, {'id': 3, 'name': 'cy'}]
struct<name: string, age: int64>
[{'id': 1, 'user': {'name': 'ana', 'age': 30}}, {'id': 2, 'user': {'name': 'bo', 'age': None}}, {'id': 3, 'user': None}, {'id': 4, 'user': None}]
```

## Notes

- komira reads both forms of a JSON file: JSON Lines (one object per line) and one JSON array of records (`[{...}, {...}]`, what pandas `read_json` reads by default). The engine infers column names and types from the start of the file; the rows are read when a query runs. A key a record lacks reads as NULL.
- `read_json(path, lines=False)` reads an array file and refuses a one-object-per-line file by name; `lines=True` reads JSON Lines and refuses an array file by name. In SQL, `read_json('file', format='auto')` (the default) reads a file whose first non-blank character is `[` as an array and any other as JSON Lines; `format='array'` on a JSON Lines file and `format='newline_delimited'` on an array file are refused.
- In SQL, `read_json('file.jsonl')`, `read_json_auto(...)`, `read_ndjson(...)` and a bare `FROM 'file.jsonl'` read the same files as `register_json`, which also takes an array file.
- A record's nested object is a STRUCT column whose fields are the keys seen in any record, in the order first seen; an integer in one record and a float in another is a DOUBLE field. Flatten it with SQL: [rank 45](../45-flatten-nested-json-columns/page.md).
- Not read, and refused by name: a list (an array value) inside a record, an object nested inside a nested object (only one level is read), an object in one record and a plain value in another, a column whose only objects are empty, and an array whose elements are not objects (an array of arrays). Lists and deeper nesting are tracked by komira-ai/komira#2515.
- `komira.pl` has `scan_ndjson` only (it refuses an array file by name: read that with `komira.read_json`); there is no eager `read_ndjson` or `read_json`, so run the lazy frame with `.collect()`.

## Related

- [How do I read a CSV file?](../1-read-csv-file/page.md) (rank 1, works)
- [How do I read a Parquet file?](../15-read-parquet-file/page.md) (rank 15, works)
- [How do I read a JSON file and write the records to a database?](../22-read-json-file-write-records-database/page.md) (rank 22, partial)
- [How do I flatten nested JSON into columns?](../45-flatten-nested-json-columns/page.md) (rank 45, partial)
