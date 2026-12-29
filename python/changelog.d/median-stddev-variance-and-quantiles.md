- **Median, standard deviation, variance and quantiles run.** `DataFrame.median`, `DataFrame.std`
  and `DataFrame.var`, their `GroupBy` forms, and the polars-shaped `Expr.median`, `Expr.std` and
  `Expr.var` run, grouped or not, with DuckDB's answers (NULLs skipped; one value gives NULL for the
  sample forms and 0.0 for the population ones); `std` and `var` take `ddof=0` (the population one) beside `ddof=1`. The new
  `Series.quantile` gives one quantile of a column as a Python float, by linear interpolation, and is
  the first `Series` method that runs a query when it is called.
