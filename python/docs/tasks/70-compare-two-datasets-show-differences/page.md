# How do I compare two datasets and show the differences?

Merge the two tables on their key with `how="outer"` and keep the rows with no partner or with different values; or ask each question on its own, with `isin` for rows only in one side and an inner `merge` for changed values.

<!-- include example.py -->
```python
from pathlib import Path

import komira

# Two versions of a small stock table, keyed by id.
Path("stock_old.csv").write_text("id,qty\n1,10\n2,5\n3,7\n")
Path("stock_new.csv").write_text("id,qty\n2,5\n3,9\n4,3\n")

old = komira.read_csv("stock_old.csv")
new = komira.read_csv("stock_new.csv")

# pandas-shaped: an outer merge on the key lines the versions up. A row with no
# partner was removed or added; a row with two different values changed.
both = old.merge(new, on="id", how="outer", suffixes=("_old", "_new"))
diff = both[both["qty_old"].isna() | both["qty_new"].isna() | (both["qty_old"] != both["qty_new"])]
diff = diff.assign(kind="changed")
diff = diff.assign(kind=diff["kind"].mask(diff["qty_new"].isna(), "removed").mask(diff["qty_old"].isna(), "added"))
diff = diff.rename(columns={"id": "key_id", "qty_old": "old_qty", "qty_new": "new_qty"})
for row in diff[["key_id", "kind", "old_qty", "new_qty"]].sort_values("key_id").materialize().to_arrow().to_pylist():
    print(row)

# The same three questions, one frame each.
removed = old[~old["id"].isin(new["id"])]
added = new[~new["id"].isin(old["id"])]
matched = old.merge(new, on="id", suffixes=("_old", "_new"))
changed = matched[matched["qty_old"] != matched["qty_new"]]
for frame in (removed, added, changed):
    print(frame.sort_values("id").materialize().to_arrow().to_pylist())
```

Output:

<!-- include expected_output.txt -->
```text
{'key_id': 1, 'kind': 'removed', 'old_qty': 10, 'new_qty': None}
{'key_id': 3, 'kind': 'changed', 'old_qty': 7, 'new_qty': 9}
{'key_id': 4, 'kind': 'added', 'old_qty': None, 'new_qty': 3}
[{'id': 1, 'qty': 10}]
[{'id': 4, 'qty': 3}]
[{'id': 3, 'qty_old': 7, 'qty_new': 9}]
```

## Notes

- `merge(how="outer")` takes the key of the side that has one. A side's value is missing where the key was not in that side, so `isna()` on it tells a removed row from an added one, and `mask` names the kind of difference.
- `!=` is missing, not true, when either value is missing, so a row whose value is missing on one side only is not reported as changed, where pandas would report it.
- `merge(indicator=True)` is refused (`UnsupportedOperation`), so the column saying which side a row came from is not available: test each side's value with `isna()`, or use `isin` as above.
- `DataFrame.compare` and `DataFrame.equals` are not defined; the merge on the key and a column comparison replace them.
- Results have no row order unless sorted, so the example sorts every answer.

## Related

- How do I find rows in A that are not in B (anti-join)? (rank 69, works)
- [How do I join two tables on a key?](../10-join-two-tables-on-key/page.md) (rank 10, works)
- [How do I left join and keep unmatched rows?](../36-left-join-keep-unmatched-rows/page.md) (rank 36, works)
- How do I join on multiple columns? (rank 73, works)
