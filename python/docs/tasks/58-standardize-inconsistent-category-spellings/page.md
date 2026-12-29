# How do I standardize inconsistent category spellings?

Trim and lower-case the column, then map the remaining misspellings with a lookup table joined in or a `when/then`, on the polars-shaped frame; the pandas-shaped frame can trim and lower-case.

The program is [example.py](example.py). komira's tests run it against the built wheel and hold what it prints to [expected_output.txt](expected_output.txt), byte for byte.

## Notes

- `str.strip_chars()` removes whitespace and `str.to_lowercase()` fixes case, so `Books`, `  books` and `BOOKS ` become `books` and group together.
- A lookup table (`fixes.csv`, joined with a left `join` and `fill_null`) turns known misspellings into the right value and leaves every other value as cleaned; `pl.when(...).then(...).otherwise(...)` does the same for a few fixes.
- On the pandas-shaped frame `.str.strip()` removes all whitespace, as pandas does, and `.str.lower()` fixes case. Its `Series.map` (newer than 0.1.1623) calls a Python function and refuses a dict, so a lookup of known spellings stays `replace` (komira-ai/komira#2370). After the clean-up, `df["category"].replace("tys", "toys")` maps a known misspelling by exact match ([rank 55](../55-replace-values-with-null/page.md)); the example leaves it out, so `tys` stays a separate group in its output.
- The polars-shaped frame's `str.replace()` rewrites text by a pattern, not a value by a lookup, so the example maps the misspellings with the lookup table or `when/then` instead.

## Related

- [How do I lowercase, trim and replace text in a column?](../42-lowercase-trim-replace-text-column/page.md) (rank 42, works)
- How do I add a column with if/else (case when) logic? (rank 30, works; no page yet)
- [How do I find (not drop) duplicate rows?](../57-find-duplicate-rows/page.md) (rank 57, works)
- [How do I replace specific values such as 'N/A' with null?](../55-replace-values-with-null/page.md) (rank 55, partial)
