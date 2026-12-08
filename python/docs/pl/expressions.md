# komira.pl: expressions

`Expr` has the operators, `alias`, `cast`, the null tests, `fill_null`,
`is_in`, `is_between`, `abs`, the aggregates, the [windows](windows.md)
(newer than 0.1.1623), `.str` and `.dt`, whose `truncate(every)` cuts a Date
or a Datetime to the start of its day (`"1d"`), week from Monday (`"1w"`) or
month (`"1mo"`), keeping its type. `forward_fill()` and `backward_fill()` (newer than 0.1.1623) fill a null with
the last or next value in the frame's sort or `over(keys, order_by=...)`,
`fill_null(strategy="forward")` and `strategy="backward"` are the same, and
`interpolate()` puts a null between two values on the line between them by row
position, leaving the nulls before the first and after the last. Each is a
[window](windows.md). `limit=`, the strategies `"min"`, `"max"`, `"mean"`,
`"zero"` and `"one"`, and `interpolate(method="nearest")` are refused by name.

Expressions are built with `col`, `lit` and
`when` (see [lazy frames](frames.md)).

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
