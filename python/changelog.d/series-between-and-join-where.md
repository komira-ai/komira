- **Range joins and `between`.** `Series.between(left, right, inclusive="both")` of the pandas-shaped
  frame says whether each value lies between two bounds, each a literal or a column of the same frame,
  with pandas' four `inclusive` values; a missing value or bound gives NULL, as SQL's `BETWEEN` does.
  With `merge(how="cross")` it is the range join pandas can write. `komira.pl`'s
  `LazyFrame.join_where(other, *predicates, suffix="_right")` is polars' inner join on conditions
  that need not be equalities, such as `col("v").is_between(col("lo"), col("hi"))`. Both are a cross
  join filtered by comparisons, run with no SQL; the answer has no row order.
