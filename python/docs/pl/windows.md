# komira.pl: windows

> **Newer than 0.1.1623.** komira 0.1.1623 and older releases do not have what this page describes. [The changelog](../../CHANGELOG.md) lists what each release added.

`expr.over(keys, order_by=...)` computes an expression per partition; an
aggregate beside row-wise values in `select`, `with_columns` or `filter` is
broadcast over the rows, as in polars. `rank` (`"average"`, `"min"`, `"max"`,
`"dense"`, `"ordinal"`), `cum_sum`, `cum_count`, `cum_min`, `cum_max` and
`rolling_sum`, `rolling_mean`, `rolling_min`, `rolling_max` (with
`min_samples`), `shift(n)` and `diff(n)` read the frame's sort or
`over(order_by=...)`. `shift` keeps the column's type, null where there is no
row `n` before (or after, for a negative `n`); `diff` of a number keeps the
type too, and `diff` of a timestamp column is a Duration of the column's unit.
`rank("ordinal")` numbers the rows by value, ties in the order of the frame's
sort or of `order_by`.

`pl.col("ts") - pl.col("prev")` of two timestamps of the same unit is a
Duration of that unit, which compares with a `datetime.timedelta` of whole
ticks by `<`, `<=`, `>`, `>=`, `==` and `!=`.

`forward_fill()` and `backward_fill()` (and `fill_null(strategy="forward")`
and `"backward"`) read the sort as well: the last or next non-null value of
the column in that order, inside the partition of `over(keys)`. They answer the
column's type (int8 to int64, float32, float64 or string). `interpolate()`
gives a null between two values the point on the line between them, by row
position (Float64 for an integer or float64 column, Float32 for float32), and
leaves the nulls before the first value and after the last. They run as
windows over windows, which the engine runs one layer at a time. `limit=` and
the other fill strategies are refused by name, as is `interpolate(method="nearest")`.

Each builds a window node run with no SQL. Refused by name: `rank("random")`
and a `seed`, `rank("ordinal")` of an unsorted frame without `order_by`,
a running, rolling or shifted window of an unsorted frame without `order_by`,
a window of a window, `shift(fill_value=...)`, `diff(null_behavior="drop")`,
`shift` or `diff` of a column type the windows do not read (a bool, an
unsigned integer, a date or time; `diff` of a string), the difference of two
timestamps of different units, and a timedelta that is not a whole number of
the Duration's ticks. `rank()` (but for `"average"`, a Float64) and
`cum_count()` are Int64 where polars gives UInt32 (see
[count types](expressions.md)).

Back to [expressions](expressions.md).
