# How do I concatenate string columns?

On the polars-shaped frame `concat_str([...], separator=" ")` joins columns with a separator, and with `ignore_nulls=True` skips a missing one; on the pandas-shaped frame `+` joins string columns.

The program is [example.py](example.py). komira's tests run it against the built wheel and hold what it prints to [expected_output.txt](expected_output.txt), byte for byte.

## Notes

- `concat_str(..., ignore_nulls=True)` skips a missing value and leaves out the separator for it, which is why `'Bo Lee'` in expected_output.txt has no double space. Without `ignore_nulls`, a row with a missing part is missing.
- On the pandas-shaped frame `+` of string columns, and `df["first"].str.cat([df["middle"], df["last"]], sep=" ")`, give a missing value where any part is missing, as pandas does; `str.cat(..., na_rep="")` puts a stand-in in its place, and the separators beside it stay. On the polars-shaped frame `+` of string columns does the same.
- `select` keeps only the columns it names; `with_columns` adds the joined column beside the others.
- `probe_pipe_operator.py` beside this page tries the `||` operator through SQL text, which is refused (komira-ai/komira#2373), and must fail with the line in `probe_pipe_operator.error.txt`.

## Related

- [How do I filter rows where a text column contains a substring?](../41-filter-rows-text-column-contains-substring/page.md) (rank 41, works)
- [How do I lowercase, trim and replace text in a column?](../42-lowercase-trim-replace-text-column/page.md) (rank 42, works)
- [How do I split a string column into several columns?](../44-split-string-column-columns/page.md) (rank 44, partial)
