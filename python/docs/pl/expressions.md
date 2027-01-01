# komira.pl: expressions

`Expr` has the operators, `alias`, `cast`, the null tests, `fill_null`,
`is_in`, `is_between`, `abs`, the aggregates, the [windows](windows.md)
(newer than 0.1.1623), `.str` and `.dt`, whose `truncate(every)` cuts a Date
or a Datetime to the start of its day (`"1d"`), week from Monday (`"1w"`) or
month (`"1mo"`), keeping its type, and `.struct`, whose `field(name)` is one
field of a struct, named by the field (newer than 0.1.1623). `forward_fill()` and `backward_fill()` (newer than 0.1.1623) fill a null with
the last or next value in the frame's sort or `over(keys, order_by=...)`,
`fill_null(strategy="forward")` and `strategy="backward"` are the same, and
`interpolate()` puts a null between two values on the line between them by row
position, leaving the nulls before the first and after the last. Each is a
[window](windows.md). `limit=`, the strategies `"min"`, `"max"`, `"mean"`,
`"zero"` and `"one"`, and `interpolate(method="nearest")` are refused by name.

Expressions are built with `col`, `lit` and
`when` (see [lazy frames](frames.md)).

**Statistics.** `median()`, `std(ddof=1)`, `var(ddof=1)` (`ddof` 1 or 0) and
(newer than 0.1.1623) `quantile(q, interpolation="nearest")` are aggregates,
null over no values. `quantile` answers as polars does by each of its
methods: over the `n` values that are not null, sorted, the index is
`(n - 1) * q`; `"nearest"` (polars' default) takes the value at that index
rounded half away from zero, `"lower"` the value at its floor, `"higher"` the
value at its ceiling, `"midpoint"` the mean of those two, and `"linear"`
interpolates between them, SQL's `quantile_cont`. Another interpolation is
refused by name.

**Strings.** `a + b` of two strings, or of a string and a str, joins them and
is null where either is. `concat_str(exprs, separator="")` joins a list of
string expressions (or column names) the same way, and with
`ignore_nulls=True` skips a null one, giving `""` when all are null; it is
named after its first expression. `.str.strip_chars()`,
`.str.strip_chars_start()` and `.str.strip_chars_end()` remove whitespace
(Unicode's White_Space, as polars does) or the characters given, and
`.str.split(by)` gives a list of the pieces per row. `.str.replace(p, v)`
changes the first match of the pattern and `.str.replace_all(p, v)` every
match. The pattern is a regular expression in the engine's dialect (RE2's
syntax without backreferences or lookaround, matched over bytes), or the text
itself with `literal=True`; in the value, `$1` and `${1}` are group 1, `$0` the
whole match and `$$` a `$`. As in polars, a pattern with no ASCII punctuation
is read as the text itself, and so is its value: `.str.replace("a", "$$")`
writes `$$`. A named group, `n=` other than 1 and a pattern that
matches the empty string (`""`, `x*`, `^`) raise `UnsupportedOperation`.
`.str.concat` and `.str.join`, which join a column into one string, are
refused by name. The verbs that run a regular expression (`strip_chars`,
`split`, `replace` and `replace_all`) take a column, not a computed string.

**Python functions.** `map_elements(f, return_dtype=None)` (newer than
0.1.1623) is the column of the Python function `f` called on each value, and
`map_batches(f, return_dtype=None, is_elementwise=True)` the column of `f`
called on the values in batches, each a `pyarrow.Array` with its nulls,
returning an array of the same length. The engine calls `f` in worker
processes when the frame runs. `f` is a plain function or a `komira.udf`,
defined at the top level of a `.py` module, which the workers import from a
copy of it:

```python
# pricing.py
def with_tax(price: float) -> float:
    return round(price * 1.2, 2)
```

```python
from pricing import with_tax

lf.with_columns(kpl.col("price").map_elements(with_tax, return_dtype="float64").alias("taxed"))
```

- The type is `return_dtype`, a dtype name or a `pyarrow.DataType` (komira.pl
  has no `pl.Float64`), else the function's return hint. The column keeps
  the expression's name, as in polars.
- `skip_nulls=True`, the default, gives a null for a null without a call, and
  `skip_nulls=False` calls `f` with None, as polars does. A `komira.udf` says
  this with its `null_mode`, which `skip_nulls` must agree with.
- polars calls a `map_batches` function once with the whole column unless
  `is_elementwise=True`; komira calls it with batches, so it takes only
  `is_elementwise=True`, and gives `f` pyarrow arrays, not polars Series.
- Refused by name: a lambda or a function of `__main__`
  (`UDF_CAPTURE_UNSUPPORTED`), `strategy="threading"`, `pass_name=True`,
  `returns_scalar=True`, `agg_list=True`, the function of an aggregate, and a
  call inside a larger expression or a filter (`LOWERING_UDF_UNSERVED`, when
  the frame runs).

## Dates and datetimes

Newer than 0.1.1623, as polars 1.44.2:

- `b - a` of two Dates is a Duration in microseconds, and of two Datetimes of
  one unit a Duration of that unit. `.dt.total_days()` and
  `.dt.total_seconds()` of a Duration count whole days or seconds, cut toward
  zero; `fractional=True` gives a Float64.
- A Date plus or minus a `datetime.timedelta` of whole days stays a Date; a
  Datetime plus or minus one keeps its unit. A part of a day beside a Date is
  refused, since polars drops it.
- `.dt.epoch(time_unit="us")` is the count since 1970-01-01 in `"s"`,
  `"ms"`, `"us"` or `"ns"` (Int64, rounded down) or `"d"` (Int32), and
  `kpl.from_epoch(column, time_unit="s")` reads such a count back: `"s"`,
  `"ms"` and `"us"` give a Datetime in microseconds, `"ns"` one in
  nanoseconds and `"d"` a Date.
- `str.to_date(format)`, `str.to_datetime(format, time_unit=)` and
  `str.strptime(dtype, format)` read text by `%Y` (four digits), `%m`, `%d`,
  `%H`, `%M`, `%S` (one or two digits), `%.f` (a point and one to six
  digits) and `%%`, with other text matched as it is, or as ISO 8601 when
  the format is None. `dtype` is a pyarrow `date32()` or
  `timestamp("ms" | "us" | "ns")`, since `komira.pl` has no polars dtype
  objects. `strict=True` fails the query on a text that does not match or
  names a day or a time that does not exist, and `strict=False` makes it null.

```python
from datetime import timedelta

lf.with_columns(
    (kpl.col("check_out") - kpl.col("check_in")).dt.total_days().alias("nights"),
    (kpl.col("opened") + timedelta(days=30)).alias("due"),
    kpl.from_epoch("epoch_ms", time_unit="ms").alias("seen"),
    kpl.col("when_text").str.to_date("%m/%d/%Y").alias("when"),
)
```

A null stays null. Refused by name: a Date beside a Datetime, two Datetimes
of different units, a time zone, `exact=False`, `ambiguous` other than
`"raise"`, a format directive outside the list above, and text that is not a
column (add it with `with_columns` first).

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
