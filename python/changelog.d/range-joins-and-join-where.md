- **Range joins.** `komira.pl`'s `LazyFrame.join_where(other, *predicates, suffix="_right")` is
  polars' inner join on conditions that need not be equalities, such as
  `col("v").is_between(col("lo"), col("hi"))`. The pandas-shaped frame spells a range join as pandas
  does: `merge(how="cross")`, then a filter with `Series.between` of the merged columns. Both are a
  cross join filtered by comparisons, run with no SQL; the answer has no row order.
