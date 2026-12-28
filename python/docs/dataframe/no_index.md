# No index, and nothing runs by accident

`len(df)`, `bool(df)`, `iter(df)` and converting a frame or a Series to an
array or an Arrow stream raise `UnsupportedOperation` naming `materialize()`.
No attribute is a column: `df.value` raises `AttributeError` saying to write
`df["value"]`, and a pandas name komira does not have (`df.loc`, `df.query`,
`komira.crosstab`, ...) raises `AttributeError` saying why and what to write
instead. `sort_values(inplace=True)`, a stable sort, `head(-n)` and `df[0:5]`
raise `UnsupportedOperation`. The methods that run a query when called are
the Series statistics `median()`, `quantile(q)`, `std()` and `var()` (newer
than 0.1.1623), each of which answers a Python float as pandas does
([Series](series.md)); `df.quantile(q)` is a one-row frame, as `df.median()`
is.

The refusals are tabled in
[the verbs document](../../../docs/design/dataframe_surface_verbs.md).
Back to [the DataFrame overview](overview.md).
