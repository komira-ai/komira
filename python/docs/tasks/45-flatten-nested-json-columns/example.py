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
