- **`DataFrame.explode` and `LazyFrame.explode`.** `df.explode("tags")` (and `komira.pl`'s
  `lf.explode("tags")`) replaces a list column by one row per element, the other columns repeating.
  In `df.explode`, a row whose list is empty or NULL gives one row holding NULL, as pandas does.
  `lf.explode` takes polars 1.44.2's `empty_as_null` and `keep_nulls`: an empty list gives one row
  holding NULL when `empty_as_null` is true (polars' default, with its DeprecationWarning when the
  argument is omitted) and no row when it is false; a NULL list likewise with `keep_nulls`
  (default true). One column, given by its name, is supported: a list of columns is refused by
  name, and so is a column that is not a list. `ignore_index` is accepted and does nothing, since a frame has no index. The frame keeps
  its row order unless it is sorted by the exploded column.
