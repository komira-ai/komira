# How do I filter rows where a text column contains a substring?

Index a pandas-shaped frame with `df["name"].str.contains("text", regex=False)`, or filter a polars-shaped one with `pl.col("name").str.contains("text", literal=True)`.

The program is [example.py](example.py). komira's tests run it against the built wheel and hold what it prints to [expected_output.txt](expected_output.txt), byte for byte.

## Notes

- On the pandas-shaped frame `str.contains` treats the pattern as a regular expression unless you pass `regex=False`, as in pandas. Pass `regex=False` for a plain substring, so `(` and `.` need no escaping; `str.startswith("text")` takes the text literally too.
- `case=False` works with the regular-expression form. Combining `case=False` with `regex=False` is refused with `UnsupportedOperation`: escape the text with `re.escape()` and use `regex=True, case=False`, or lower-case the column first.
- On the polars-shaped frame `str.contains` takes only `literal=True`, the text itself; a regular expression is refused. For a match that ignores case, lower-case the column with `str.to_lowercase()` and look for the lower-case text. `str.starts_with` and `str.ends_with` take the text literally.
- Rows come back in no promised order unless the frame is sorted: add `sort_values` or `sort`.

## Related

- [How do I filter rows where a value is in a list?](../29-filter-rows-value-list/page.md) (rank 29, works)
- [How do I extract part of a string with a regex?](../40-extract-part-string-regex/page.md) (rank 40, works)
- [How do I lowercase, trim and replace text in a column?](../42-lowercase-trim-replace-text-column/page.md) (rank 42, works)
