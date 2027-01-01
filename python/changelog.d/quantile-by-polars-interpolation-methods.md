- **komira.pl's quantile by each of polars' methods.** `Expr.quantile(q, interpolation)` and
  `LazyGroupBy.quantile(q, interpolation)` answer as polars does by `"nearest"` (polars' default, so
  `quantile(q)` now runs), `"lower"`, `"higher"`, `"midpoint"` and `"linear"`, grouped or not; another
  interpolation is refused by name, naming the five. The pandas-shaped quantiles are unchanged. It
  needs a libkomira that has these methods; an older one refuses the plan by name.
