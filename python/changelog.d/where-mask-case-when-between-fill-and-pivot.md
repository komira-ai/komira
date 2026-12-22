- **where, mask, case_when, between, floor division, cut, fills and pivots.** On the pandas-shaped
  frame, `Series.where(cond, other=None)`, `Series.mask(cond, other=None)` and
  `Series.case_when([(cond, value), ...])` choose per row with a plan's CASE (a missing condition is
  not true), `Series.between(left, right, inclusive="both")` compares both ends, and `//` and `%`
  of a Series are Python's floor division and remainder (an integer divided by 0 is missing).
  `komira.cut(s, edges, right=True, labels=[...] or False)` labels the ranges of a list of edges.
  On a sorted frame, `Series.ffill()`, `Series.bfill()` and `Series.interpolate()` fill missing
  values from the neighbouring rows, as windows over windows. `DataFrame.pivot(index=, columns=,
  values=)`, `DataFrame.pivot_table(values, index, columns, aggfunc, fill_value)`,
  `komira.pivot_table(df, ...)` and `komira.crosstab(a, b)` make one column per value of a column;
  each runs a small query at the call for the distinct values (at most 10,000) and returns a frame
  that reads the input again when it runs. In `komira.pl`, `Expr.forward_fill()`,
  `Expr.backward_fill()` and `Expr.interpolate()` fill in the frame's sort or `over(order_by=...)`,
  `Expr.fill_null(strategy="forward")` and `strategy="backward"` do the same, and
  `LazyFrame.pivot(on, on_columns, index=, values=, aggregate_function=)` makes the columns from
  the values it is given and runs nothing. Unlike pandas, `between` of a missing
  value is missing and `interpolate` answers float64. Refused by name: `inplace=True`, `limit`, `limit_area`,
  `margins=True`, an int `bins` and `labels=None` of `cut`, and `ffill()`, `bfill()` and
  `interpolate()` over every column of a frame.
