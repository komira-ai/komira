# Series

Comparisons, `+ - * /` (true division, as Python's), unary `-`,
`& | ~` over boolean Series, `isna()` and `notna()` (and `isnull()`,
`notnull()`, newer than 0.1.1623; [missing values](missing_values.md)), `isin([...])` with at most 64 values (and
`isin(other["k"])`, a [semi join](merge.md), newer than 0.1.1623), the
[window verbs](windows.md) (newer than 0.1.1623), `dtype` and `astype(dtype)`
(newer than 0.1.1623) ([names and types](names_and_types.md)). The
[`.str`](str_accessor.md) and [`.dt`](dt_accessor.md) accessors (newer than
0.1.1623) have pages of their own. The `.struct` accessor of a struct column
(newer than 0.1.1623; [readers](readers.md) reads a JSON record's nested object
as one) has `field(name)`, or `field(position)`, one field of each value, as
pandas' `Series.struct.field`; a field the struct does not have raises
`KeyError`, listing its fields, and so `df.assign(name=df["s"].struct.field("name"))`
flattens a struct into columns. A Series works only in its own frame's verbs
(`isin(other["k"])` aside, newer than 0.1.1623): one of another frame,
or one taken before `df["x"] = ...` changed its frame, raises
`UnsupportedOperation`.

The statistics `s.median()`, `s.quantile(q=0.5)`, `s.std(ddof=1)` and
`s.var(ddof=1)` (newer than 0.1.1623) are the Series methods that run a query
when called: as in pandas each answers a Python float, NaN when the column
has no values (and the sample `std` and `var` of one value). Each is one
aggregate of the plan (`median`, `quantile_cont`, `stddev_samp` or
`stddev_pop`, `var_samp` or `var_pop`). `quantile` interpolates linearly and
takes one `q` from 0 to 1; a list of fractions and an `interpolation` other
than `"linear"` are refused by name, and so are a `ddof` other than 0 or 1
and `skipna=False`.

`s.round(decimals=0)` rounds an int or float column (int8 to int64, float32,
float64) to `decimals` places, halves to even as pandas does: `2.5` becomes
`2.0` and `0.5` becomes `0.0`, while SQL's `round` rounds halves away from
zero (`round(2.5)` is 3). A negative `decimals` rounds left of the point
(`round(-2)` of 1250 is 1200), and an int column is
unchanged for `decimals >= 0`. The result has the column's type. `decimals` is
an int within int32. A decimal, unsigned, string or other column, and the
`*args` and `**kwargs` pandas ignores, are refused by name.

`s.where(cond, other=None)` and `s.mask(cond, other=None)` (newer than
0.1.1623) keep the value where `cond` holds (`where`) or where it does not
(`mask`), and take `other`, which is missing by default, a literal or a Series
of the frame, elsewhere; `cond` is a boolean Series, a comparison, or a function
of the Series. `s.case_when([(cond, value), ...])` takes the first pair whose
condition holds and keeps the Series' own value where none does.
`s.between(left, right, inclusive="both")` is the comparison of both ends
(`"both"`, `"neither"`, `"left"` or `"right"`), the bounds literals or Series
of the frame. `s // x` and `s % x` (and `x // s`, `x % s`) are Python's floor
division and remainder: an integer keeps its type and the remainder takes the
sign of the divisor, and a float gives `floor(a / b)` and `a - b * floor(a / b)`.
On a sorted frame, `s.ffill()`, `s.bfill()` and `s.interpolate()` (newer than
0.1.1623) fill missing values from the neighbouring rows
([missing values](missing_values.md)); `interpolate` answers float64, where
`ffill` and `bfill` keep the type.
`komira.cut(s, edges, right=True, labels=[...] or False)` gives each value the
label of the range of the list of edges it falls in (see below).

Unlike pandas:

- A missing condition is not true: `where` gives `other` for it, `mask` keeps
  the value, and `case_when` goes on to the next pair.
- An integer divided by 0 with `//` or `%` is missing, where pandas gives inf
  (or an error); a float gives inf, -inf or NaN as Python's float does.
- `between` of a missing value, or with a missing bound, is missing, where
  pandas gives False.
- `labels=False` of `cut` gives int64 bin numbers from 0, with missing values
  for a value in no range, where pandas gives a float.
- `where`, `mask` and `case_when` take int8 to int64, uint8 to uint32,
  float32, float64 and string Series; another column type is refused by name,
  as are a string put in a number column and a number in a string column.
  `inplace=True`, an `axis` other than 0 and `level` are refused by name.
- `cut` takes a list of at least two increasing edges, at most 256, of numbers
  (`float("inf")` and `-inf` allowed); an int `bins`, `labels=None`,
  `retbins=True` and `duplicates` other than `"raise"` are refused by name, as
  is a uint64 column, since the edges are compared in int64 or float64.
  `precision` and `ordered` change nothing, since the labels are strings.

`s.value_counts()` (newer than 0.1.1623) is refused by name: pandas gives a
Series indexed by the values, and a komira Series has no index. Count the rows
per value with `df.groupby(column).size()`, and sort them with
`sort_values("size", ascending=False)`.

`s.map(f)` (newer than 0.1.1623) is the Series of a Python function called
on each value, and `df.assign(y=df["x"].map(f))` adds it as a column. `f` is
declared with `@komira.udf`, which takes its return type from the function's
hint or `return_dtype=`, or is a plain function with a return hint; either is
defined at the top level of a `.py` module, which the engine's worker
processes import from a copy of it when the frame runs:

```python
# scores.py
import komira

@komira.udf
def grade(points: int) -> str:
    return "pass" if points >= 50 else "fail"
```

```python
import komira
from scores import grade

df = komira.read_parquet("results.parquet")
df = df.assign(grade=df["points"].map(grade))
```

- A null is given no call and gives a null under `komira.udf`'s default
  `null_mode="propagate"`; `null_mode="manual"` calls the function with None.
  A plain function takes pandas' `na_action`: None calls it with None,
  `"ignore"` gives a null.
- A function that raises fails the frame's run with `UDF_RAISED`, naming the
  row in its batch; a worker that dies fails it with `UDF_WORKER_CRASHED`, and
  the session's next run starts a new worker.
- Refused by name: a dict or a Series as the mapping, a lambda or a function
  nested in another, a function of more than one argument, a `row` or
  `map_batches_frame` function, and a call inside a larger expression or a
  filter (`LOWERING_UDF_UNSERVED`, when the frame runs).

`s.apply(func)` (newer than 0.1.1623) is pandas' `Series.apply` of a function:
pandas 3.0.6 calls it on each value as `s.map(func)` does, a missing value
included, and komira builds the column `s.map(func)` builds:
`df.assign(grade=df["points"].apply(grade))` is the column above.

- The column's type is the function's return type; pandas infers its dtype
  from the values instead, so an int function of an int column with a missing
  value is int64 here and float64 in pandas. A frame of no rows with a
  function's column fails when it runs (komira-ai/komira#2944), where pandas
  gives an empty Series of the input's dtype. A value the type cannot hold
  fails the run with `UDF_RETURN_TYPE_MISMATCH`, naming the row and the value.
- A plain function is given None for a missing value, where pandas gives NaN
  in a float column. A `komira.udf` gives a null for a null without a call
  under its default `null_mode="propagate"`, where pandas calls it with NaN:
  the answers agree for a function whose NaN gives NaN (arithmetic), and
  `null_mode="manual"` calls it with None, as a plain function is.
- Refused by name: `args=` and keyword arguments for the function (the call
  passes the value alone), `by_row=False` (which passes the whole Series), a
  method name such as `"sum"`, and a list, tuple or dict of functions (which
  pandas aggregates with); `by_row` other than `"compat"` and False is a
  `ValueError` (pandas' apply fails an assertion). What `s.map(f)` refuses is refused too.

Back to [the DataFrame overview](overview.md).
