# How do I select columns and filter rows?

Index a pandas-shaped frame with a boolean Series to pick the rows and with a list of column names to pick the columns, in either order.

<!-- include example.py -->
```python
from pathlib import Path

import komira

Path("orders.csv").write_text(
    "order_id,customer,region,amount\n"
    "1,Ana,east,120\n"
    "2,Bo,west,80\n"
    "3,Ana,east,45\n"
    "4,Cy,north,200\n"
    "5,Bo,west,150\n"
)

# pandas-shaped: a boolean Series picks rows, a list of names picks columns.
df = komira.read_csv("orders.csv")
big = df[df["amount"] > 100][["order_id", "customer", "amount"]]
print(big.sort_values("order_id").materialize().to_arrow().to_pylist())

# Several conditions, and a list of allowed values with isin.
east_or_north = df[(df["amount"] >= 45) & df["region"].isin(["east", "north"])]
print(east_or_north[["order_id", "region"]].sort_values("order_id").materialize().to_arrow().to_pylist())

# The columns can be picked first: the condition reads a column of that frame.
picked = df[["order_id", "customer", "amount"]]
big = picked[picked["amount"] > 100]
print(big.sort_values("order_id").materialize().to_arrow().to_pylist())

west_big = df[(df["region"] == "west") & (df["amount"] > 100)][["order_id"]]
print(west_big.materialize().to_arrow().to_pylist())
```

Output:

<!-- include expected_output.txt -->
```text
[{'order_id': 1, 'customer': 'Ana', 'amount': 120}, {'order_id': 4, 'customer': 'Cy', 'amount': 200}, {'order_id': 5, 'customer': 'Bo', 'amount': 150}]
[{'order_id': 1, 'region': 'east'}, {'order_id': 3, 'region': 'east'}, {'order_id': 4, 'region': 'north'}]
[{'order_id': 1, 'customer': 'Ana', 'amount': 120}, {'order_id': 4, 'customer': 'Cy', 'amount': 200}, {'order_id': 5, 'customer': 'Bo', 'amount': 150}]
[{'order_id': 5}]
```

## Notes

- Combine conditions with `&` / `|`, each side in parentheses.
- `Series.isin([...])` keeps the rows whose value is in a list.
- Rows come back in no promised order unless the frame is sorted: add `sort_values`.

## Related

- [How do I filter rows where a value is in a list?](../29-filter-rows-value-list/page.md) (rank 29, works)
- [How do I select or drop columns?](../34-select-drop-columns/page.md) (rank 34, works)
- [How do I filter rows where a text column contains a substring?](../41-filter-rows-text-column-contains-substring/page.md) (rank 41, works)
- [How do I filter rows by a date range?](../83-filter-rows-date-range/page.md) (rank 83, works)
