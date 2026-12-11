# How do I compute a rolling average?

Sort a pandas-shaped frame and call `rolling(3).mean()` on a column (`min_periods=1` averages the first rows over the rows there are), or sort a polars-shaped one and use `kpl.col(...).rolling_mean(3, min_samples=1)`.

<!-- include example.py -->
```python
from pathlib import Path

import komira
import komira.pl as kpl

Path("sales.csv").write_text(
    "day_no,sales\n"
    "1,10\n"
    "2,20\n"
    "3,60\n"
    "4,40\n"
    "5,50\n"
)

# pandas-shaped: sort the frame, then rolling(3, min_periods=1).mean() of a
# column averages the row and the two before it; the first rows average over
# the rows there are.
df = komira.read_csv("sales.csv").sort_values("day_no")
early = df.assign(avg3=df["sales"].rolling(3, min_periods=1).mean())
print(early.materialize().to_arrow().to_pylist())

# rolling(3).mean() gives a missing value until three rows are there.
full = df.assign(avg3=df["sales"].rolling(3).mean())
print(full.materialize().to_arrow().column("avg3").to_pylist())

# polars-shaped: rolling_mean reads the frame's sort; min_samples=1 answers
# from the first row, as min_periods=1 does.
lf = kpl.scan_csv("sales.csv").sort("day_no").with_columns(
    kpl.col("sales").rolling_mean(3, min_samples=1).alias("avg3")
)
print(lf.collect().to_arrow().to_pylist())
```

Output:

<!-- include expected_output.txt -->
```text
[{'day_no': 1, 'sales': 10, 'avg3': 10.0}, {'day_no': 2, 'sales': 20, 'avg3': 15.0}, {'day_no': 3, 'sales': 60, 'avg3': 30.0}, {'day_no': 4, 'sales': 40, 'avg3': 40.0}, {'day_no': 5, 'sales': 50, 'avg3': 50.0}]
[None, None, 30.0, 40.0, 50.0]
[{'day_no': 1, 'sales': 10, 'avg3': 10.0}, {'day_no': 2, 'sales': 20, 'avg3': 15.0}, {'day_no': 3, 'sales': 60, 'avg3': 30.0}, {'day_no': 4, 'sales': 40, 'avg3': 40.0}, {'day_no': 5, 'sales': 50, 'avg3': 50.0}]
```

## Notes

- The window is the row and the two rows before it in the frame's sort, so with `min_periods=1` the first rows average over fewer than three values. The mean of an integer column is a float.
- `rolling(3)` gives a missing value (`None` in `to_pylist()`) until three rows are there; `min_periods=1` answers from the first row. The result is float64.
- On the pandas-shaped frame, `rolling` needs a sorted frame (`sort_values`) and is refused on an unsorted one; a centred or time-based window (`rolling("7D")`, `center=True`) is refused by name.
- The polars-shaped `rolling_mean(window_size, min_samples=...)` reads the frame's sort or `over(order_by=...)`; `min_samples` is the polars name of `min_periods`.
- Rolling windows are exact only in the data's order: sort by day so the output order is promised.

## Related

- How do I compare each row with the previous row (lag, lead, change)? (rank 77, works)
- How do I group by month or week? (rank 80, works)
