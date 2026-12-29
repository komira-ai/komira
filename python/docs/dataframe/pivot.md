# pivot, pivot_table and crosstab

> **Newer than 0.1.1623.** komira 0.1.1623 and older releases do not have what this page describes. [The changelog](../../CHANGELOG.md) lists what each release added.

```python
df = komira.read_csv("sales.csv")
by_product = df.pivot_table(index="region", columns="product", values="amount", aggfunc="sum")
wide = df.pivot(index="name", columns="quarter", values="score")
counts = komira.crosstab(df["team"], df["priority"])
```

Each makes one column per distinct value of a column, named by the value as
text, and one row per key of the index, sorted by the key.

- **`df.pivot_table(values, index, columns, aggfunc="mean", fill_value=None)`**
  (and `komira.pivot_table(df, ...)`): `values` and `columns` are one column
  each as a str, `index` a str or a list of str. `aggfunc` is `"sum"`,
  `"mean"`, `"count"`, `"min"`, `"max"` or `len`. A row with a missing index
  key or a missing `columns` value is left out, and for `mean`, `min` and `max`
  so is a row whose value is missing. A cell with no row is missing, or
  `fill_value`; `sum` and `count` of a cell that has rows but no values are 0.
  `sum` is int64 of an int column and float64 of a float column, `count` and
  `len` int64, `mean` float64, `min` and `max` the column's type.
- **`df.pivot(columns=, index=, values=)`**: each a column as a str, all
  three required. A cell is the one value, missing where there is no row. A
  pair with two rows is a `ValueError`, "Index contains duplicate entries,
  cannot reshape", as in pandas. A missing index value is a row of its own,
  last; a missing `columns` value is refused by name.
- **`komira.crosstab(df["a"], df["b"])`** counts the rows of each pair of
  values, 0 for a pair that never occurs, int64. With `values=df["c"]` and an
  `aggfunc` it is `pivot_table` of that column, with no fill.

**They run a query at the call.** A frame is a plan, and no other verb runs one,
but the new columns are named by values in the data. Each of these three
runs a small plan when it is called, for the distinct values of the `columns`
column (and `pivot` also for a pair with two rows), and returns a frame that
reads the input again when it runs, so the input is read twice and nothing is
held in memory between the two. The input must be able to be read twice. At
most 10,000 distinct values are taken; more is refused by name, so filter the
frame first. `komira.pl`'s [`LazyFrame.pivot`](../pl/frames.md) is given the
values and runs nothing at the call.

Refused by name with `UnsupportedOperation`: a list as `values` or `columns`
(one column each), `values=None`, `index=None`, an `aggfunc` other than the
six above, `margins=True`, `dropna=False`, `observed=False`, `sort=False`, a
`columns` column that is not a string or integer column, a value that is also
an index column's name, and for `crosstab` `rownames`, `colnames`,
`margins=True`, `normalize` and `dropna=False`. `df.unstack()`, `df.stack()` and
`komira.get_dummies()` are not supported yet.

Back to [the DataFrame overview](overview.md).
