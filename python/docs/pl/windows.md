# komira.pl: windows

> **Newer than 0.1.1623.** komira 0.1.1623 and older releases do not have what this page describes. [The changelog](../../CHANGELOG.md) lists what each release added.

`expr.over(keys, order_by=...)` computes an expression per partition; an
aggregate beside row-wise values in `select`, `with_columns` or `filter` is
broadcast over the rows, as in polars. `rank` (`"average"`, `"min"`, `"max"`,
`"dense"`), `cum_sum`, `cum_count`, `cum_min`, `cum_max` and `rolling_sum`,
`rolling_mean`, `rolling_min`, `rolling_max` (with `min_samples`), `shift(n)`
and `diff(n)` read the frame's sort or `over(order_by=...)`. `shift` and
`diff` keep the column's type, null where there is no row `n` before (or
after, for a negative `n`).

`forward_fill()` and `backward_fill()` (and `fill_null(strategy="forward")`
and `"backward"`) read the sort as well: the last or next non-null value of
the column in that order, inside the partition of `over(keys)`. They answer the
column's type (int8 to int64, float32, float64 or string). `interpolate()`
gives a null between two values the point on the line between them, by row
position (Float64 for an integer or float64 column, Float32 for float32), and
leaves the nulls before the first value and after the last. They run as
windows over windows, which the engine runs one layer at a time. `limit=` and
the other fill strategies are refused by name, as is `interpolate(method="nearest")`.

Each builds a window node run with no SQL. Refused by name: `rank("ordinal")`,
a running, rolling or shifted window of an unsorted frame without `order_by`,
a window of a window, `shift(fill_value=...)`, `diff(null_behavior="drop")`,
and `shift` or `diff` of a column type the windows do not read (a bool, an
unsigned integer, a date or time; `diff` of a string). `rank()` (but for `"average"`, a Float64) and
`cum_count()` are Int64 where polars gives UInt32 (see
[count types](expressions.md)).

Back to [expressions](expressions.md).
