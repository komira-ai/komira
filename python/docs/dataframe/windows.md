# Windows

> **Newer than 0.1.1623.** komira 0.1.1623 and older releases do not have what this page describes. [The changelog](../../CHANGELOG.md) lists what each release added.

```python
by_day = orders.sort_values("day")
by_day["running"] = by_day.groupby("id")["value"].cumsum()
orders["share"] = orders["value"] / orders.groupby("id")["value"].transform("sum")
above = orders[orders["value"] > orders.groupby("id")["value"].transform("mean")]
```

A window gives one value per row, as a `Series` of the frame, to assign or to
filter by, alone or in an expression:

- **`df.groupby(k)["c"].transform(f)`**, `f` one of `"sum"`, `"mean"`,
  `"min"`, `"max"`, `"count"`: the row's group reduced; an empty sum is 0.
- On a sorted frame ([row order](row_order.md)), **`cumsum()`, `cummin()` and
  `cummax()`** of a column or of `df.groupby(k)["c"]`, in the sort's order
  (missing values first or last as the sort put them), and
  **`rolling(n, min_periods=None)`** with `sum()`, `mean()`, `min()` and
  `max()` (float64; missing when fewer than `min_periods`, by default `n`, of
  the window's rows hold a value).
- On a sorted frame, **`shift(periods=1)`** of a column or of
  `df.groupby(k)["c"]`: the value `periods` rows before (within the group), or
  `-periods` rows after when negative, missing where there is no such row; the
  column keeps its type (int64, float64, string or timestamp of any unit).
  **`diff(periods=1)`** is `s - s.shift(periods)`: float64 for an int64 or
  float64 column, and for a timestamp column a duration of the column's unit
  (`duration_us` for `timestamp_us`), exact, with no float cast. **`pct_change(periods=1)`**
  is `s / s.shift(periods) - 1`, float64 as pandas gives it; a previous
  value of 0 makes `pct_change` inf, -inf or NaN, as pandas divides (a
  previous -0.0 counts as 0, so the infinity takes the value's sign, where
  pandas flips it). `pct_change` reads int64 and float64 columns.
- On a sorted frame, **`ffill()`, `bfill()` and `interpolate()`** of a column
  fill the missing values from the neighbouring rows: [missing values](missing_values.md).
- **`rank(method=..., na_option=..., ascending=..., pct=False)`** of a column or
  of a group's column, as float64, with `method` one of `"average"` (pandas'
  default), `"min"`, `"max"`, `"dense"` or `"first"`; a missing value's rank
  is missing (`na_option="keep"`), last (`"bottom"`) or first (`"top"`).
  `method="first"` breaks ties by the order of the rows, so it needs a sorted
  frame, and ties keep the sort's order. With `pct=True` each rank is divided
  by the count of non-missing values of the group (`"keep"`) or by every row
  of the group (`"top"` and `"bottom"`); for `method="dense"` the divisor is
  the number of distinct values ranked.
- A duration `Series` (the difference of two timestamps, or `diff` of a
  timestamp) compares with a `datetime.timedelta` by `<`, `<=`, `>`, `>=`, `==`
  and `!=`, on either side. The timedelta must be a whole number of the
  column's ticks (microseconds for `duration_us`), and `isna()` and `notna()`
  read a duration.

Under `groupby(dropna=True)` a row whose key is missing gets a missing value.
A GroupBy (and a Series) taken before `df["x"] = ...` changed the frame is
stale, so take `df.groupby(k)["c"]` again for each window you set, and set a
window of a sorted frame on that sorted frame, not on the frame it was sorted
from.

**Refused by name** with `UnsupportedOperation`: a running, rolling or
shifted window of a frame that is not sorted; `rank(method="first")` of a
frame that is not sorted (sort it first); `shift` of a column of another
type than int64, float64, string or timestamp, and its `fill_value`, `freq`
and `suffix`; `pct_change` of a timestamp, `pct_change(fill_method=...)` and
`freq`; the difference of two timestamps of different units; a timedelta that
is not a whole number of the duration's ticks; `df.shift()` and the others
over every column of a frame; a centred or time-based `rolling`; a Python
function in `transform`.

Back to [the DataFrame overview](overview.md).
