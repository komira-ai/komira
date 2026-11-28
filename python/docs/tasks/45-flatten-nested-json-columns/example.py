import json
from pathlib import Path

import komira

# Records with a nested object. A record may lack the object, hold null, or
# lack one of its fields.
orders = [
    {"id": 1, "customer": {"name": "ana", "age": 30}},
    {"id": 2, "customer": {"name": "bo"}},
    {"id": 3, "customer": None},
    {"id": 4},
]
Path("orders.json").write_text(json.dumps(orders, indent=1))

with komira.Session() as s:
    s.register_json("orders", "orders.json")

    # The nested object is one struct column; Arrow hands it back as dicts.
    nested = s.sql("SELECT id, customer FROM orders").to_arrow()
    print(nested.schema.field("customer").type)
    print(sorted(nested.to_pylist(), key=lambda row: row["id"]))

    # s.field takes one field out; the column is named by the field.
    flat = s.sql("SELECT id, customer.name, customer.age FROM orders ORDER BY id").to_arrow()
    print(flat.column_names)
    print(flat.to_pylist())

    # unnest(s) takes every field out, one column per field.
    wide = s.sql("SELECT id, unnest(customer) FROM orders ORDER BY id").to_arrow()
    print(wide.column_names)
    print(wide.to_pylist())

    # To filter on a field, take it out in a subquery, then filter its column.
    older = s.sql(
        "SELECT id, name FROM (SELECT id, customer.name AS name, customer.age AS age FROM orders)"
        " WHERE age > 25 ORDER BY id"
    ).to_arrow()
    print(older.to_pylist())
