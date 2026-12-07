# komira.pl: expressions

`Expr` has the operators, `alias`, `cast`, the null tests, `fill_null`,
`is_in`, `is_between`, `abs`, the aggregates, the [windows](windows.md)
(newer than 0.1.1623), `.str` and `.dt`, whose `truncate(every)` cuts a Date
or a Datetime to the start of its day (`"1d"`), week from Monday (`"1w"`) or
month (`"1mo"`), keeping its type. Expressions are built with `col`, `lit` and
`when` (see [lazy frames](frames.md)).

**Statistics.** `median()`, `std(ddof=1)`, `var(ddof=1)` (`ddof` 1 or 0) and
(newer than 0.1.1623) `quantile(q, interpolation="linear")` are aggregates,
null over no values. `quantile` interpolates linearly between the two nearest
values, SQL's `quantile_cont`; polars' default interpolation is `"nearest"`,
which is refused by name, as are its other methods, so write
`interpolation="linear"`.

**Count types.** polars answers a count as UInt32, and `komira.pl` answers
it as Int64: `len()`, `count()`, `n_unique()`, `str.len_chars()`, and
`sum()` of a boolean or a UInt32 column. The values are polars'; only the
type differs, in `schema` and in the collected frame. The engine casts to no
UInt32 yet. A program that needs polars' types casts the count's column
after collecting, with polars itself:

```python
import polars as pl

counts = lf.select(kpl.len()).collect().to_polars()
counts = counts.with_columns(pl.col("len").cast(pl.UInt32))
```
