# The `.dt` accessor

> **Newer than 0.1.1623.** komira 0.1.1623 and older releases do not have what this page describes. [The changelog](../../CHANGELOG.md) lists what each release added.

`s.dt`, on a timestamp or a date column: `year`, `quarter`, `month`, `day`,
`dayofweek` (Monday is 0) and `dayofyear`; of a timestamp also `hour`,
`minute`, `second`, `microsecond` and `floor(freq)` to one unit (`"D"`, `"h"`,
`"min"`, `"s"`, `"ms"`, `"us"`). Each field is int64. A week or a month has no
fixed length, and `floor("W")`, `floor("MS")` and `floor("ME")` are refused,
as pandas refuses them: bucket by week or month with
[`df.resample(rule, on=column)`](groupby.md#resample).
`s.dt.date` is the date of a timestamp column (newer than 0.1.1623).

## Date and timestamp arithmetic

Newer than 0.1.1623, as pandas over Arrow-backed columns:

- `b - a` of two date columns is a duration in seconds, and of two timestamp
  columns of one unit a duration of that unit; a timestamp column minus a
  `datetime` takes the column's unit.
- A date column plus or minus a `datetime.timedelta` is a timestamp in
  microseconds (`df["a"] + timedelta(days=7)` is midnight seven days on); a
  timestamp column plus or minus one keeps its unit.
- The `.dt` of a duration has `days`, the whole days rounded down (minus
  half a second is -1 day, as in pandas), and `total_seconds()`, a float64.

```python
from datetime import timedelta

df["nights"] = (df["check_out"] - df["check_in"]).dt.days
df["due"] = df["opened"] + timedelta(days=30)
df["took"] = (df["closed"] - df["opened"]).dt.total_seconds()
```

A null on either side gives null. Refused by name: a date beside a
timestamp, two timestamps of different units, a column with a time zone, a
`datetime` with a time zone, and any other operator. `.dt.seconds` and
`.dt.microseconds` of a duration are refused, since over an Arrow duration
pandas gives a part of the clock and not the timedelta's component; read
`total_seconds()`.

## `komira.to_datetime`

Newer than 0.1.1623. `komira.to_datetime(s, ...)` reads a Series as pandas'
`to_datetime` does:

- an integer column with `unit="s"`, `"ms"`, `"us"` or `"ns"` (`"ns"` when
  none is given) is a count since 1970-01-01 in that unit, a timestamp of
  that unit;
- a text column with `format=` is read by `%Y` (four digits), `%m`, `%d`,
  `%H`, `%M`, `%S` (one or two digits), `%f` (one to six digits) and `%%`,
  with any other text matched as it is; with no format, or
  `format="ISO8601"`, it is read as ISO 8601: `YYYY-MM-DD`, then optionally
  `T` or a space and `HH:MM:SS` with up to six fraction digits. The result
  is a timestamp in microseconds;
- `errors="raise"` (the default) fails the query on a text that does not
  match the format or names a day or a time that does not exist (February 30,
  hour 24), and `errors="coerce"` makes that value null;
- a timestamp column is returned as it is.

```python
df["when"] = komira.to_datetime(df["when_text"], format="%m/%d/%Y")
df["seen"] = komira.to_datetime(df["epoch_ms"], unit="ms")
```

Refused by name: `format="mixed"`, `dayfirst`, `yearfirst`, `utc=True`,
`exact=False`, an `origin` other than `"unix"`, a format directive outside
the list above, a text expression that is not a column (add it as a column
first), and a date, float or unsigned 64-bit column.

`s.dt.day_name()` and `s.dt.month_name()`, on a timestamp or a date column,
are the English name of each value's weekday (`"Monday"` .. `"Sunday"`) and
month (`"January"` .. `"December"`), as a string column; a missing value gives
a missing name, and a timestamp names the day of its date. `locale=` is
refused: the names are English only.

Back to [the DataFrame overview](overview.md).
