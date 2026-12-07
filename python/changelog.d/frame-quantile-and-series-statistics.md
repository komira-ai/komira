- **Quantiles of frames and groups, and the Series statistics.** `DataFrame.quantile(q)` gives a
  one-row frame of each column's quantile and `GroupBy.quantile(q)` one row per group, by linear
  interpolation (pandas' default; another `interpolation`, `method="table"` and a list of fractions
  are refused by name); `"quantile"` in `agg` is the fraction 0.5. `Series.median`, `Series.std` and
  `Series.var` run at once and give a Python float, as `Series.quantile` does. In `komira.pl`,
  `Expr.quantile(q, interpolation="linear")` and `LazyGroupBy.quantile(q, "linear")` are the same
  quantile; polars' default interpolation, `"nearest"`, is refused by name.
