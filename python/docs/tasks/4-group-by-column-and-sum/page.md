# How do I group by a column and sum another column?

Call `df.groupby("region")["amount"].sum()` (or `agg(total=("amount", "sum"))` to name the output) on a pandas-shaped frame, or `group_by("region").agg(kpl.col("amount").sum())` on a polars-shaped one.

<!-- include example.py -->
```python
from pathlib import Path

import komira
import komira.pl as kpl

Path("orders.csv").write_text(
    "order_id,region,amount\n"
    "1,east,120.5\n"
    "2,west,80.0\n"
    "3,east,45.25\n"
    "4,north,200.0\n"
    "5,west,150.5\n"
)

# pandas-shaped: groupby sorts the groups by their keys, as pandas does.
# agg names the output column.
df = komira.read_csv("orders.csv")
named = df.groupby("region").agg(total=("amount", "sum"))
print(named.materialize().to_arrow().to_pylist())

# Without a name, the sum keeps the column's name.
print(df.groupby("region")["amount"].sum().materialize().to_arrow().to_pylist())

# polars-shaped: group_by has no row order, so sort the answer; alias names
# the output column.
lf = kpl.scan_csv("orders.csv")
named = lf.group_by("region").agg(kpl.col("amount").sum().alias("total")).sort("region")
print(named.collect().to_arrow().to_pylist())
by_region = lf.group_by("region").agg(kpl.col("amount").sum()).sort("region")
print(by_region.collect().to_arrow().to_pylist())
```

Output:

<!-- include expected_output.txt -->
```text
[{'region': 'east', 'total': 165.75}, {'region': 'north', 'total': 200.0}, {'region': 'west', 'total': 230.5}]
[{'region': 'east', 'amount': 165.75}, {'region': 'north', 'amount': 200.0}, {'region': 'west', 'amount': 230.5}]
[{'region': 'east', 'total': 165.75}, {'region': 'north', 'total': 200.0}, {'region': 'west', 'total': 230.5}]
[{'region': 'east', 'amount': 165.75}, {'region': 'north', 'amount': 200.0}, {'region': 'west', 'amount': 230.5}]
```

## Notes

- `groupby(...)` sorts the groups by their keys, as pandas does (`sort=True`); with `sort=False` the rows come back in no promised order. A polars-shaped `group_by` promises no order either, so sort the answer with `.sort(...)`.
- A pandas-shaped `groupby` leaves out the rows whose key is missing; `dropna=False` keeps them as one group, last. The polars-shaped `group_by` keeps a NULL key as a group of its own.
- Missing values are skipped by `sum`. A group with no values sums to 0 in the pandas-shaped frame; `sum(min_count=1)` leaves it missing.
- The key columns come first in the answer and are always columns: a komira frame has no index, so `as_index` changes nothing.
- A sum of an integer column is `int64`, and a sum of a float column, as in the example, is `float64`. A polars-shaped `.alias("total")` names the output column, as `agg(total=...)` does on the pandas-shaped frame.
- `agg` takes the name of a reduction (`"sum"`, `"mean"`, `"min"`, `"max"`, `"count"`, `"size"`, `"nunique"`), not a Python function. `komira.NamedAgg` is refused: use a tuple, `agg(out=("column", "func"))`.

## Related

- [How do I count how many times each value appears?](../9-count-each-value/page.md) (rank 9, works)
- [How do I sort rows by one or more columns?](../8-sort-rows-by-columns/page.md) (rank 8, works)
- How do I compute several aggregates at once with named outputs? (rank 25, works; no page yet)
- [How do I compute summary statistics of a column?](../24-compute-summary-statistics-column/page.md) (rank 24, partial)
