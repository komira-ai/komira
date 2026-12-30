# How do I explode a list column into one row per element?

Call `.explode(column)` on the pandas-shaped frame (`LazyFrame.explode(column)` on the polars-shaped one); the other columns repeat on every element's row.

The program is [example.py](example.py). komira's tests run it against the built wheel and hold what it prints to [expected_output.txt](expected_output.txt), byte for byte.

## Notes

- An empty or NULL list is where the two forms differ, and each follows its own model. `explode` follows pandas: such a row gives one row whose element is NULL (pandas shows it as NaN). `LazyFrame.explode` follows polars 1.44.2 and takes its `empty_as_null` and `keep_nulls`: by default both kinds of row give a NULL row, `empty_as_null=False` drops the empty list's row and `keep_nulls=False` the NULL list's. Both lower to the same plan node, which carries the choice as two flags.
- `explode` takes one column, by name. A list of columns is refused (explode them one after another), and so is a column that is not a list. The exploded column has the list's element type, where pandas gives an `object` column. `ignore_index` is accepted and changes nothing, since a komira frame has no index.
- The list column here comes from `str.split` on the frame. A list column cannot be read from a file yet: Parquet is read flat, and JSON arrays are not read as lists.

## Related

- [How do I split a string column into several columns?](../44-split-string-column-columns/page.md) (rank 44, partial)
- [How do I flatten nested JSON into columns?](../45-flatten-nested-json-columns/page.md) (rank 45, partial)
- [How do I melt (unpivot) wide data to long?](../52-melt-wide-data-long/page.md) (rank 52, works)
