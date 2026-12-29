# How do I lowercase, trim and replace text in a column?

Chain `.str.strip()`, `.str.lower()` and `.str.replace()` on a column of the pandas-shaped frame, or `str.strip_chars()`, `str.to_lowercase()` and `str.replace()` on the polars-shaped frame.

The program is [example.py](example.py). komira's tests run it against the built wheel and hold what it prints to [expected_output.txt](expected_output.txt), byte for byte.

## Notes

- `.str.strip()` removes all whitespace (tabs, newlines, the no-break space), as pandas does; `.str.lstrip()` and `.str.rstrip()` remove it at one end, and each takes the characters to remove instead (`.str.strip("-")`). Strip a column, not a computed value: `.str.strip()` comes first in a chain.
- `.str.replace()` replaces the text itself by default (`regex=False`), as pandas does; `regex=True` takes a regular expression. `n=` (first n occurrences) and a function as the replacement are refused.
- The polars-shaped frame has `str.to_lowercase()` and `str.strip_chars()` (with `str.strip_chars_start()` and `str.strip_chars_end()`). Its `str.replace()` changes the first match and `str.replace_all()` every match; the pattern is a regular expression unless `literal=True`, and `$1` in the value is the first group. A regular expression over a computed column is refused today, so the example strips in one `with_columns` and replaces in the next.
- Rows come back in no promised order unless the frame is sorted: add `sort_values` or `sort`.

## Related

- [How do I filter rows where a text column contains a substring?](../41-filter-rows-text-column-contains-substring/page.md) (rank 41, works)
- [How do I concatenate string columns?](../43-concatenate-string-columns/page.md) (rank 43, partial)
- [How do I split a string column into several columns?](../44-split-string-column-columns/page.md) (rank 44, partial)
