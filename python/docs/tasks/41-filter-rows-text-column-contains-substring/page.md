# How do I filter rows where a text column contains a substring?

Use `WHERE name LIKE '%text%'` (or `contains(name, 'text')`) in SQL, or index a pandas-shaped frame with `df["name"].str.contains("text", regex=False)`.

The program is [example.py](example.py). komira's tests run it against the built wheel and hold what it prints to [expected_output.txt](expected_output.txt), byte for byte.

## Notes

- In `LIKE`, `%` matches any run of text and `_` one character; `contains(name, 'text')` and `starts_with(name, 'text')` take the text literally, so `(` and `.` need no escaping.
- On the pandas-shaped frame `str.contains` treats the pattern as a regular expression unless you pass `regex=False`, as in pandas. Pass `regex=False` for a plain substring.
- `case=False` works with the regular-expression form. Combining `case=False` with `regex=False` is refused with `UnsupportedOperation`: escape the text with `re.escape()` and use `regex=True, case=False`, or use `ILIKE` in SQL.
- `strpos()`, `position(... IN ...)` and a `LIKE` with an `ESCAPE` character are refused today; use `contains()` for a text that holds `%` or `_`.
- Rows come back in no promised order unless the query sorts them: add `ORDER BY` or `sort_values`.

## Related

- [How do I filter rows where a value is in a list?](../29-filter-rows-value-list/page.md) (rank 29, works)
- [How do I extract part of a string with a regex?](../40-extract-part-string-regex/page.md) (rank 40, works)
- [How do I lowercase, trim and replace text in a column?](../42-lowercase-trim-replace-text-column/page.md) (rank 42, works)
