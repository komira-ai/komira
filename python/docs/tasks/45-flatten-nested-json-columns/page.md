# How do I flatten nested JSON into columns?

Read the file with `komira.read_json`: a record's nested object is a struct column. `df["s"].struct.field("name")` takes one field out as a column, as pandas' `Series.struct.field`, and in `komira.pl` `col("s").struct.field("name")` does the same and `lf.unnest("s")` replaces the struct column by one column per field, as polars does.

<!-- include example.py -->
```python
import json
from pathlib import Path

import komira
import komira.pl as pl

# Records with a nested object. A record may lack the object, hold null, or
# lack one of its fields.
orders = [
    {"id": 1, "customer": {"name": "ana", "age": 30}},
    {"id": 2, "customer": {"name": "bo"}},
    {"id": 3, "customer": None},
    {"id": 4},
]
Path("orders.json").write_text(json.dumps(orders, indent=1))

# pandas-shaped: the nested object is one struct column.
df = komira.read_json("orders.json")
print(df.dtypes)

# .struct.field takes one field out; assign makes it a column of its own.
flat = df.assign(
    name=df["customer"].struct.field("name"),
    age=df["customer"].struct.field("age"),
).drop(columns="customer")
print(flat.sort_values("id").materialize().to_arrow().to_pylist())

# polars-shaped: unnest replaces the struct column by one column per field.
Path("orders.jsonl").write_text("".join(json.dumps(o) + "\n" for o in orders))
wide = pl.scan_ndjson("orders.jsonl").unnest("customer").sort("id").collect().to_arrow()
print(wide.column_names)
print(wide.to_pylist())
```

Output:

<!-- include expected_output.txt -->
```text
{'id': 'int64', 'customer': 'struct'}
[{'id': 1, 'name': 'ana', 'age': 30}, {'id': 2, 'name': 'bo', 'age': None}, {'id': 3, 'name': None, 'age': None}, {'id': 4, 'name': None, 'age': None}]
['id', 'name', 'age']
[{'id': 1, 'name': 'ana', 'age': 30}, {'id': 2, 'name': 'bo', 'age': None}, {'id': 3, 'name': None, 'age': None}, {'id': 4, 'name': None, 'age': None}]
```

## Notes

- The struct column keeps every record: an object that is null or absent in a record, and a field the object lacks, read as NULL in the flat columns, and a null or absent object is None in the dicts Arrow returns. The fields are the keys seen in any record, in the order first seen; an integer in one record and a float in another is a DOUBLE field.
- `.struct.field` takes a field's name or its position among the fields (`field(0)` is `name` here). A field the struct does not have raises `KeyError`, listing the fields it has; `.struct` on a column that is not a struct raises `AttributeError`.
- `struct.field` in `komira.pl` names its column by the field; rename it with `alias`. `unnest` keeps the other columns in their places, and refuses a column that is not a struct, or a field named like another column.
- `komira.pl.scan_ndjson` reads one object per line, so the polars-shaped part writes the same records as JSON Lines; `komira.read_json` reads both forms.
- Only one level of nesting is read: an object inside a nested object, a list (an array value) anywhere in a record, and an object in one record against a plain value in another are refused by name when the file is read. pandas' `json_normalize` is not in komira.
- Lists and deeper nesting are tracked by komira-ai/komira#2515.

## Related

- [How do I read a JSON file into a table?](../14-read-json-file-table/page.md) (rank 14, partial)
- [How do I read a JSON file and write the records to a database?](../22-read-json-file-write-records-database/page.md) (rank 22, partial)
- [How do I split a string column into several columns?](../44-split-string-column-columns/page.md) (rank 44, partial)
