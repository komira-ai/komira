- **shift and diff of timestamps, `GroupBy.shift` and `GroupBy.diff`, and more rank methods.** On a
  sorted pandas-shaped frame, `Series.shift` of a timestamp column keeps its type, and
  `Series.diff` of one gives a duration of the column's unit; `GroupBy.shift` and `GroupBy.diff`
  do the same within each group. A window may now order by a timestamp of any unit. The
  difference of two timestamps of one unit is a duration, which compares with a
  `datetime.timedelta` of whole ticks, and `isna()` and `notna()` read a duration. `rank` takes
  the methods `"average"` (pandas' default), `"max"` and `"first"` (on a sorted frame, ties in the
  sort's order) and `pct=True`. In `komira.pl`, `Expr.shift` and `Expr.diff` read a timestamp
  column, and `Expr.rank("ordinal")` numbers the rows with ties in the order of the frame's sort
  or of `over(order_by=...)`. A difference of timestamps of different units is refused by name.
