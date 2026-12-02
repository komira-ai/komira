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

`s.value_counts()` (newer than 0.1.1623) is refused by name: pandas gives a
Series indexed by the values, and a komira Series has no index. Count the rows
per value with `df.groupby(column).size()`, and sort them with
`sort_values("size", ascending=False)`.

Back to [the DataFrame overview](overview.md).
