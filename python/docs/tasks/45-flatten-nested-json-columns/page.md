# How do I flatten nested JSON into columns?

Read the file with `komira.read_json` or `Session.register_json`: a record's nested object is a struct column, and SQL flattens it with `s.field` (one field) or `unnest(s)` (every field, one column each).

<!-- include example.py -->
```python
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
```

Output:

<!-- include expected_output.txt -->
```text
struct<name: string, age: int64>
[{'id': 1, 'customer': {'name': 'ana', 'age': 30}}, {'id': 2, 'customer': {'name': 'bo', 'age': None}}, {'id': 3, 'customer': None}, {'id': 4, 'customer': None}]
['id', 'name', 'age']
[{'id': 1, 'name': 'ana', 'age': 30}, {'id': 2, 'name': 'bo', 'age': None}, {'id': 3, 'name': None, 'age': None}, {'id': 4, 'name': None, 'age': None}]
['id', 'name', 'age']
[{'id': 1, 'name': 'ana', 'age': 30}, {'id': 2, 'name': 'bo', 'age': None}, {'id': 3, 'name': None, 'age': None}, {'id': 4, 'name': None, 'age': None}]
[{'id': 1, 'name': 'ana'}]
```

## Notes

- The struct column keeps every record: an object that is null or absent in a record, and a field the object lacks, read as NULL in the flat columns, and a null or absent object is None in the dicts Arrow returns. The fields are the keys seen in any record, in the order first seen; an integer in one record and a float in another is a DOUBLE field.
- `s.field` names its column by the field, and `unnest(s)` names its columns by the fields. `unnest(s) AS z` is refused by name, and so is `unnest` outside the SELECT list or on a column that is not a struct. A field that is not there is refused by name with the fields the struct has.
- `s.field` flattens in the SELECT list. In WHERE it is refused by name (the filter cannot yet tell which rows a struct field is NULL for), so take the field out in a subquery and filter that column, as the program does. As an ORDER BY or GROUP BY key it is not bound yet either: select it in a subquery and order or group by the output column.
- Only one level of nesting is read: an object inside a nested object, a list (an array value) anywhere in a record, and an object in one record against a plain value in another are refused by name when the file is read. `t.s.field` with a table name in front is not read either.
- There is no `json_normalize` and no `.struct` accessor on a komira frame: flatten in SQL, or take the struct column as dicts with `to_arrow()`.
- Lists, deeper nesting, and a field used directly in WHERE, ORDER BY or GROUP BY are tracked by komira-ai/komira#2515.

## Related

- [How do I read a JSON file into a table?](../14-read-json-file-table/page.md) (rank 14, partial)
- [How do I read a JSON file and write the records to a database?](../22-read-json-file-write-records-database/page.md) (rank 22, partial)
- [How do I split a string column into several columns?](../44-split-string-column-columns/page.md) (rank 44, partial)
