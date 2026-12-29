# How do I select or drop columns?

Name the columns you want: in a list of names on the pandas-shaped frame, or with `select` on the polars-shaped one. To drop columns, call `drop` on either frame.

The program is [example.py](example.py). komira's tests run it against the built wheel and hold what it prints to [expected_output.txt](expected_output.txt), byte for byte.

## Notes

- The pandas-shaped frame takes `df.drop(columns=[...])` and `df.drop([...], axis=1)`, a list or one name. A name the frame lacks raises `KeyError`, unless you pass `errors="ignore"`, which skips it. A komira frame has no index, so `drop` of row labels (`axis=0`, `index=`) raises `UnsupportedOperation`, and so does a `drop` that would leave no column.
- `komira.pl` frames take `select("a", "b")`, or column expressions such as `select(kpl.col("a"), kpl.col("b"))`, and `drop("a", "b")`, which keeps the other columns in the table's order; `drop` of a name the frame lacks raises `KeyError` unless you pass `strict=False`.
- Nothing runs until `materialize()` (pandas-shaped) or `collect()` (polars-shaped); both give a result you read with `to_arrow()`.
- Rows come back in no promised order unless the frame sorts them: add `sort_values` or `sort`. The example sorts by `order_id`, which every printed frame keeps.

## Related

- [How do I select columns and filter rows?](../2-select-columns-filter-rows/page.md) (rank 2, works)
- [How do I add a new column computed from other columns?](../3-add-computed-column/page.md) (rank 3, works)
- [How do I rename columns?](../16-rename-columns/page.md) (rank 16, works)
- [How do I reorder columns?](../66-reorder-columns/page.md) (rank 66, works)
