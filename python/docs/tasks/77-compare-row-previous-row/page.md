# How do I compare each row with the previous row (lag, lead, change)?

On a sorted frame use `shift()`, `diff()` and `pct_change()` of a column, in the pandas shape or in `komira.pl` (`shift()` and `diff()`); `shift(-1)` looks one row ahead.

<!-- include example.py -->
```python
from pathlib import Path

import komira
import komira.pl as kpl

# Daily sales, one row per step t.
Path("sales.csv").write_text("t,sales\n1,10\n2,13\n3,13\n4,9\n")

# polars-shaped: sort the frame, then shift(1) looks at the previous row,
# shift(-1) at the next one and diff() is the change from the previous row.
# Where there is no such row the value is None; diff keeps the int type.
lf = kpl.scan_csv("sales.csv").sort("t").with_columns(
    kpl.col("sales").shift(1).alias("prev"),
    kpl.col("sales").shift(-1).alias("nxt"),
    kpl.col("sales").diff().alias("change"),
)
for row in lf.collect().to_arrow().to_pylist():
    print(row)

# pandas-shaped: the same on a sorted frame; diff and pct_change answer floats, as pandas.
df = komira.read_csv("sales.csv").sort_values("t")
changes = df.assign(
    prev=df["sales"].shift(1),
    nxt=df["sales"].shift(-1),
    change=df["sales"].diff(),
    pct=df["sales"].pct_change(),
)
for row in changes.materialize().to_arrow().to_pylist():
    row["pct"] = None if row["pct"] is None else round(row["pct"], 4)
    print(row)

# polars-shaped again, without the next row: the same shift and diff.
lf = kpl.scan_csv("sales.csv").sort("t").with_columns(
    kpl.col("sales").shift(1).alias("prev"),
    kpl.col("sales").diff().alias("change"),
)
for row in lf.collect().to_arrow().to_pylist():
    print(row)
```

Output:

<!-- include expected_output.txt -->
```text
{'t': 1, 'sales': 10, 'prev': None, 'nxt': 13, 'change': None}
{'t': 2, 'sales': 13, 'prev': 10, 'nxt': 13, 'change': 3}
{'t': 3, 'sales': 13, 'prev': 13, 'nxt': 9, 'change': 0}
{'t': 4, 'sales': 9, 'prev': 13, 'nxt': None, 'change': -4}
{'t': 1, 'sales': 10, 'prev': None, 'nxt': 13, 'change': None, 'pct': None}
{'t': 2, 'sales': 13, 'prev': 10, 'nxt': 13, 'change': 3.0, 'pct': 0.3}
{'t': 3, 'sales': 13, 'prev': 13, 'nxt': 9, 'change': 0.0, 'pct': 0.0}
{'t': 4, 'sales': 9, 'prev': 13, 'nxt': None, 'change': -4.0, 'pct': -0.3077}
{'t': 1, 'sales': 10, 'prev': None, 'change': None}
{'t': 2, 'sales': 13, 'prev': 10, 'change': 3}
{'t': 3, 'sales': 13, 'prev': 13, 'change': 0}
{'t': 4, 'sales': 9, 'prev': 13, 'change': -4}
```

## Notes

- A row with no previous (or next) row reads `None`, and so does its change.
- The pandas-shaped verbs read the frame's sort as the row order, so sort first: on a frame that is not sorted, `df["sales"].shift(1)` is refused with `UnsupportedOperation`, as `rolling` is. `shift(n)` goes `n` rows back and `shift(-n)` `n` rows ahead; `diff(n)` is `x - x.shift(n)` and `pct_change(n)` is `x / x.shift(n) - 1`, and both answer float64, as pandas does for an integer column. A previous value of 0 gives `inf`, `-inf` or `NaN` in `pct_change`, as pandas divides.
- `shift` keeps the column's type, so the frame's `prev` above is an integer column with a NULL; pandas itself holds that column as float64 with `NaN`, which is what `to_pandas()` gives. `fill_value`, `freq` and `suffix` are refused by name.
- In `komira.pl`, `shift` and `diff` read the frame's sort, or `.over(..., order_by=...)`, and `diff` keeps the integer type as polars does. `diff(null_behavior="drop")` is refused by name.
- `shift` reads int64, float64, string and timestamp columns, and `diff` int64, float64 and timestamp ones, the `diff` of a timestamp being a duration of its unit, as pandas gives a timedelta; `pct_change` reads int64 and float64 (in `komira.pl` `diff` also reads int8 to int32 and float32). A column of another type is refused by name. In `pct_change` a previous value of -0.0 counts as 0, so its infinity takes the sign of the value, where pandas flips it.

## Related

- How do I compute a rolling average? (rank 76, works)
- How do I add days to a date or take the difference between dates? (rank 79, partial)
