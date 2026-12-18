# How do I select or drop columns?

Name the columns you want: in `SELECT`, in a list of names on the pandas-shaped frame, or with `select` on the polars-shaped one. To drop columns, write `SELECT * EXCLUDE (...)` in SQL, or call `drop` on either frame.

The program is [example.py](example.py). komira's tests run it against the built wheel and hold what it prints to [expected_output.txt](expected_output.txt), byte for byte.

## Notes

- `SELECT * EXCLUDE (region, note)` is every column but those named, in the table's order, as in DuckDB; one name may go without the parentheses (`* EXCLUDE note`), and the names match in any case. A table-qualified star takes the list too: `SELECT o.* EXCLUDE (note) FROM orders AS o JOIN customers AS c ON ...`. Over a join, `* EXCLUDE (k)` drops the column `k` of both sides. A name the star does not have, and a list that names every column, are refused with a `BindError` naming them. DuckDB's `* REPLACE (...)` and `* RENAME (...)` are not built and are refused by name: write the column with its expression or `AS` instead.
- The pandas-shaped frame takes `df.drop(columns=[...])` and `df.drop([...], axis=1)`, a list or one name. A name the frame lacks raises `KeyError`, unless you pass `errors="ignore"`, which skips it. A komira frame has no index, so `drop` of row labels (`axis=0`, `index=`) raises `UnsupportedOperation`, and so does a `drop` that would leave no column.
- `komira.pl` frames take `select("a", "b")` and `drop("a", "b")`; `drop` of a name the frame lacks raises `KeyError` unless you pass `strict=False`.
- Nothing runs until `materialize()` (pandas-shaped) or `collect()` (polars-shaped); both give a result you read with `to_arrow()`.
- Rows come back in no promised order unless the query sorts them: add `ORDER BY`, `sort_values` or `sort`. The example sorts by `order_id`, which every printed frame keeps.

## Related

- [How do I select columns and filter rows?](../2-select-columns-filter-rows/page.md) (rank 2, works)
- [How do I add a new column computed from other columns?](../3-add-computed-column/page.md) (rank 3, works)
- [How do I rename columns?](../16-rename-columns/page.md) (rank 16, works)
- [How do I reorder columns?](../66-reorder-columns/page.md) (rank 66, works)
