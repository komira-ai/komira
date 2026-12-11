# How do I join on multiple columns?

Name every key: `merge(on=["x", "y"])` on the pandas-shaped frame, `join(on=["x", "y"])` on the polars-shaped one.

<!-- include example.py -->
```python
from pathlib import Path

import komira
import komira.pl as pl

Path("sales.csv").write_text(
    "region,product,units\n"
    "east,apple,10\n"
    "east,pear,5\n"
    "west,apple,7\n"
    "west,pear,3\n"
)
Path("prices.csv").write_text(
    "region,product,price\n"
    "east,apple,2\n"
    "east,pear,4\n"
    "west,apple,3\n"
    "north,apple,9\n"
)

# pandas-shaped: merge(on=[...]) names every key; a key named alike on both
# sides appears once. Selecting columns names the ones you want.
sales = komira.read_csv("sales.csv")
prices = komira.read_csv("prices.csv")
merged = sales.merge(prices, on=["region", "product"])
chosen = merged[["region", "product", "units", "price"]]
print(chosen.sort_values(["region", "product"]).materialize().to_arrow().to_pylist())

# sort=True sorts the answer by the keys.
by_keys = sales.merge(prices, on=["region", "product"], sort=True)
print(by_keys.materialize().to_arrow().to_pylist())

# Sorting the merge with sort_values gives the same rows.
print(merged.sort_values(["region", "product"]).materialize().to_arrow().to_pylist())

# polars-shaped: join(on=[...]).
joined = pl.scan_csv("sales.csv").join(pl.scan_csv("prices.csv"), on=["region", "product"])
print(joined.sort("region", "product").collect().to_arrow().to_pylist())
```

Output:

<!-- include expected_output.txt -->
```text
[{'region': 'east', 'product': 'apple', 'units': 10, 'price': 2}, {'region': 'east', 'product': 'pear', 'units': 5, 'price': 4}, {'region': 'west', 'product': 'apple', 'units': 7, 'price': 3}]
[{'region': 'east', 'product': 'apple', 'units': 10, 'price': 2}, {'region': 'east', 'product': 'pear', 'units': 5, 'price': 4}, {'region': 'west', 'product': 'apple', 'units': 7, 'price': 3}]
[{'region': 'east', 'product': 'apple', 'units': 10, 'price': 2}, {'region': 'east', 'product': 'pear', 'units': 5, 'price': 4}, {'region': 'west', 'product': 'apple', 'units': 7, 'price': 3}]
[{'region': 'east', 'product': 'apple', 'units': 10, 'price': 2}, {'region': 'east', 'product': 'pear', 'units': 5, 'price': 4}, {'region': 'west', 'product': 'apple', 'units': 7, 'price': 3}]
```

## Notes

- A row joins only when every key matches: `west` / `pear` has no price and `north` / `apple` has no sale, so neither is in the answer. Joining on `region` alone would pair every `east` sale with every `east` price.
- All four lines answer the same rows with the columns `region`, `product`, `units`, `price`: a key named alike on both sides appears once in `merge` and `join`, and a column selection such as `merged[[...]]` lists the columns you choose.
- A row whose key is NULL matches nothing; unlike pandas, `merge` does not pair NULL keys with each other.
- A join returns rows in no promised order: add `sort_values`, `sort=True` or `sort`.
- Keys with different names: `merge(left_on=[...], right_on=[...])` and `join(left_on=[...], right_on=[...])`.

## Related

- How do I join two tables on a key? (rank 10, works; no page yet)
- [How do I left join and keep unmatched rows?](../36-left-join-keep-unmatched-rows/page.md) (rank 36, works)
- How do I cross join two tables? (rank 71, works)
- How do I join many tables in one query? (rank 74, works)
- How do I join where a value falls between two bounds? (rank 75, works)
