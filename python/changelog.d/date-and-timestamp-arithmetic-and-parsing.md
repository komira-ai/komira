- **Date and timestamp arithmetic, epoch counts and parsing in both DataFrame skins.** In the
  pandas-shaped frame, `b - a` of two date or two timestamp columns is a duration whose `.dt` has
  `days` and `total_seconds()`; a date or timestamp column plus or minus a `datetime.timedelta`
  moves it; `.dt.date` is a timestamp's date; and `komira.to_datetime` reads an integer column of
  epoch counts (`unit=`) or a text column (`format=`, ISO 8601 when none, `errors="coerce"`). In
  `komira.pl`, the same subtraction gives a Duration with `.dt.total_days()` and
  `.dt.total_seconds()`; a Date or Datetime moves by a `timedelta`; `.dt.epoch(time_unit)` and
  `kpl.from_epoch(column, time_unit)` go to and from epoch counts; and `str.to_date`,
  `str.to_datetime` and `str.strptime` read text. Results equal pandas 3.0.6's and polars
  1.44.2's, held to answers the pinned DuckDB gave. A text that does not match its format fails
  the query, or is null with `errors="coerce"` or `strict=False`.
