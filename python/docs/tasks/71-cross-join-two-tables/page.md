# How do I cross join two tables?

Use `merge(how="cross")` on a pandas-shaped frame: every row of one table is paired with every row of the other.

<!-- include example.py -->
```python
from pathlib import Path

import komira

Path("sizes.csv").write_text("size\nS\nM\nL\n")
Path("colors.csv").write_text("color,code\nred,1\nblue,2\n")

# pandas-shaped: merge with how="cross" takes no keys and pairs every row of
# one frame with every row of the other.
sizes = komira.read_csv("sizes.csv")
colors = komira.read_csv("colors.csv")
crossed = sizes.merge(colors, how="cross")
pairs = crossed[["size", "color"]].sort_values(["size", "color"])
print(pairs.materialize().to_arrow().to_pylist())

# The number of pairs is the number of rows of the cross join.
n = crossed.agg(n=("size", "size"))
print(n.materialize().to_arrow().to_pylist())

# Every column of both frames is kept.
both = crossed.sort_values(["size", "color"])
print(both.materialize().to_arrow().to_pylist())
```

Output:

<!-- include expected_output.txt -->
```text
[{'size': 'L', 'color': 'blue'}, {'size': 'L', 'color': 'red'}, {'size': 'M', 'color': 'blue'}, {'size': 'M', 'color': 'red'}, {'size': 'S', 'color': 'blue'}, {'size': 'S', 'color': 'red'}]
[{'n': 6}]
[{'size': 'L', 'color': 'blue', 'code': 2}, {'size': 'L', 'color': 'red', 'code': 1}, {'size': 'M', 'color': 'blue', 'code': 2}, {'size': 'M', 'color': 'red', 'code': 1}, {'size': 'S', 'color': 'blue', 'code': 2}, {'size': 'S', 'color': 'red', 'code': 1}]
```

## Notes

- The result has as many rows as the two tables multiplied: 3 sizes by 2 colors is 6 rows. A cross join of two large tables is very large, so filter first or ask whether a join on a key is what you want.
- A cross join takes no keys: `merge(how="cross")` refuses `on`, `left_on` and `right_on`.
- When both frames have a column of one name, `merge(how="cross")` keeps both and suffixes them `_x` and `_y`, as pandas does; the example uses distinct names so none is renamed.
- Rows come back in no promised order unless the frame is sorted: add `sort_values`.

## Related

- How do I match each row to the nearest earlier timestamp (as-of join)? (rank 72, gap; no page yet)
- How do I join on multiple columns? (rank 73, works)
- How do I join many tables in one query? (rank 74, works)
- How do I join where a value falls between two bounds? (rank 75, works)
