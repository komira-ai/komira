# How do I compare each row with the previous row (lag, lead, change)?

On a sorted frame use `shift()`, `diff()` and `pct_change()` of a column, in the pandas shape or in `komira.pl` (`shift()` and `diff()`); `shift(-1)` looks one row ahead.

The program is [example.py](example.py). komira's tests run it against the built wheel and hold what it prints to [expected_output.txt](expected_output.txt), byte for byte.

## Notes

- A row with no previous (or next) row reads `None`, and so does its change.
- The pandas-shaped verbs read the frame's sort as the row order, so sort first: on a frame that is not sorted, `df["sales"].shift(1)` is refused with `UnsupportedOperation`, as `rolling` is. `shift(n)` goes `n` rows back and `shift(-n)` `n` rows ahead; `diff(n)` is `x - x.shift(n)` and `pct_change(n)` is `x / x.shift(n) - 1`, and both answer float64, as pandas does for an integer column. A previous value of 0 gives `inf`, `-inf` or `NaN` in `pct_change`, as pandas divides.
- `shift` keeps the column's type, so the frame's `prev` in `example.py` is an integer column with a NULL; pandas itself holds that column as float64 with `NaN`, which is what `to_pandas()` gives. `fill_value`, `freq` and `suffix` are refused by name.
- In `komira.pl`, `shift` and `diff` read the frame's sort, or `.over(..., order_by=...)`, and `diff` keeps the integer type as polars does. `diff(null_behavior="drop")` is refused by name.
- `shift` reads int64, float64, string and timestamp columns, and `diff` int64, float64 and timestamp ones, the `diff` of a timestamp being a duration of its unit, as pandas gives a timedelta; `pct_change` reads int64 and float64 (in `komira.pl` `diff` also reads int8 to int32 and float32). A column of another type is refused by name. In `pct_change` a previous value of -0.0 counts as 0, so its infinity takes the sign of the value, where pandas flips it.

## Related

- How do I compute a rolling average? (rank 76, works)
- How do I add days to a date or take the difference between dates? (rank 79, partial)
