# How do I find rows in A that are not in B (anti-join)?

Keep the rows of A with no match in B: a left `merge` and a test that B's key is missing, or `df[~df["k"].isin(other["k"])]`, on a pandas-shaped frame, or `join(how="anti")` on a polars-shaped one.

<!-- include example.py -->
```python
from pathlib import Path

import komira
import komira.pl as pl

Path("customers.csv").write_text("id,name\n1,Ana\n2,Bo\n3,Cy\n4,Di\n")
Path("orders.csv").write_text("order_id,customer_id\n10,1\n11,1\n12,3\n")

customers = komira.read_csv("customers.csv")
orders = komira.read_csv("orders.csv")

# pandas-shaped: a left merge, then keep the rows whose key found no partner.
matched = customers.merge(orders, left_on="id", right_on="customer_id", how="left")
idle = matched[matched["customer_id"].isna()][["id", "name"]]
print(idle.sort_values("id").materialize().to_arrow().to_pylist())

# ~isin with a column of the other frame is an anti join too.
idle = customers[~customers["id"].isin(orders["customer_id"])]
print(idle.sort_values("id").materialize().to_arrow().to_pylist())

# polars-shaped: join(how="anti").
lf = pl.scan_csv("customers.csv").join(
    pl.scan_csv("orders.csv"), left_on="id", right_on="customer_id", how="anti"
)
print(lf.sort("id").collect().to_arrow().to_pylist())
```

Output:

<!-- include expected_output.txt -->
```text
[{'id': 2, 'name': 'Bo'}, {'id': 4, 'name': 'Di'}]
[{'id': 2, 'name': 'Bo'}, {'id': 4, 'name': 'Di'}]
[{'id': 2, 'name': 'Bo'}, {'id': 4, 'name': 'Di'}]
```

## Notes

- An anti join returns only A's columns, and a row of A once however many rows of B match it. The left `merge` gives a row of A once for each match, but a row with no match comes once, so the rows it keeps are each there once.
- After the left `merge`, test B's key (`customer_id`) for missing: it is missing exactly where a row of A found no partner. Another column of B can be missing in a row that did match.
- A missing key matches nothing, so a row of A whose key is missing is kept by all three forms.
- On the pandas-shaped frame, `isin(other["k"])` with a Series of another frame (of the same session) is a condition of `df[...]` and nothing else: do not combine it with `&` or `|`; filter with it alone, then filter that result by the other conditions.
- `merge(how="left_anti")`, `merge(how="anti")` and `merge(indicator=True)` are refused by name; write `~isin` or the left `merge` instead.
- Rows come back in no promised order unless the frame is sorted: add `sort_values` or `sort`.

## Related

- [How do I join two tables on a key?](../10-join-two-tables-on-key/page.md) (rank 10, works)
- [How do I left join and keep unmatched rows?](../36-left-join-keep-unmatched-rows/page.md) (rank 36, works)
- How do I compare two datasets and show the differences? (rank 70, works)
- How do I join on multiple columns? (rank 73, works)
