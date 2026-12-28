# How do I compute a rolling average?

Sort a pandas-shaped frame and call `rolling(3).mean()` on a column (`min_periods=1` averages the first rows over the rows there are), or sort a polars-shaped one and use `kpl.col(...).rolling_mean(3, min_samples=1)`.

The program is [example.py](example.py). komira's tests run it against the built wheel and hold what it prints to [expected_output.txt](expected_output.txt), byte for byte.

## Notes

- The window is the row and the two rows before it in the frame's sort, so with `min_periods=1` the first rows average over fewer than three values. The mean of an integer column is a float.
- `rolling(3)` gives a missing value (`None` in `to_pylist()`) until three rows are there; `min_periods=1` answers from the first row. The result is float64.
- On the pandas-shaped frame, `rolling` needs a sorted frame (`sort_values`) and is refused on an unsorted one; a centred or time-based window (`rolling("7D")`, `center=True`) is refused by name.
- The polars-shaped `rolling_mean(window_size, min_samples=...)` reads the frame's sort or `over(order_by=...)`; `min_samples` is the polars name of `min_periods`.
- Rolling windows are exact only in the data's order: sort by day so the output order is promised.

## Related

- How do I compare each row with the previous row (lag, lead, change)? (rank 77, works)
- How do I group by month or week? (rank 80, works)
