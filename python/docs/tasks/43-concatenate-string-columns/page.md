# How do I concatenate string columns?

In SQL, `concat(a, ' ', b)` joins columns and `concat_ws(' ', a, b, c)` joins them with a separator and skips a missing one; on the pandas-shaped frame `+` joins string columns, and on the polars-shaped frame `concat_str` does both. The SQL `||` operator is not supported yet.

The program is [example.py](example.py). komira's tests run it against the built wheel and hold what it prints to [expected_output.txt](expected_output.txt), byte for byte.

## Notes

- `concat` and `concat_ws` both skip a NULL value, as in DuckDB: `concat('Cy', NULL)` is `'Cy'`. `concat_ws` also leaves out the separator for it, which is why `'Bo Lee'` in expected_output.txt has no double space.
- The `||` operator is refused by name. In DuckDB `'a' || NULL` is NULL, which differs from `concat`, and the engine cannot yet return a NULL string for it, so it does not answer with the `concat` result instead. Use `concat` where no value can be NULL.
- On the pandas-shaped frame `+` of string columns, and `df["first"].str.cat([df["middle"], df["last"]], sep=" ")`, give a missing value where any part is missing, as pandas does; `str.cat(..., na_rep="")` puts a stand-in in its place. On the polars-shaped frame `+` and `concat_str` do the same, and `concat_str(..., ignore_nulls=True)` skips a missing part, as `concat_ws` does.
- `concat` takes string columns only: `concat(1, first)` is refused, so cast a number to text first.
- Because `||` is missing, this task is partial: komira-ai/komira#2373. `probe_pipe_operator.py` beside this page tries it and must fail with the line in `probe_pipe_operator.error.txt`. The day it runs, this page's check goes red, and the page and the catalogue status change with it.

## Related

- [How do I filter rows where a text column contains a substring?](../41-filter-rows-text-column-contains-substring/page.md) (rank 41, works)
- [How do I lowercase, trim and replace text in a column?](../42-lowercase-trim-replace-text-column/page.md) (rank 42, works)
- [How do I split a string column into several columns?](../44-split-string-column-columns/page.md) (rank 44, partial)
