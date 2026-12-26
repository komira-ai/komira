# How do I convert a column to numbers, turning bad values into null?

On a polars-shaped frame, `pl.col(name).cast("int64", strict=False)` (or `"float64"`) turns text into numbers and every value that is not a number into null.

The program is [example.py](example.py). komira's tests run it against the built wheel and hold what it prints to [expected_output.txt](expected_output.txt), byte for byte.

## Notes

- Empty fields and text such as `oops` or `n/a` become null; the converted column aggregates like any number column, skipping the nulls.
- Without `strict=False`, and in the pandas-shaped `astype`, a value that is not a number fails the query.
- Each reads text as its own library does. polars `cast` reads ASCII digits with a sign, and for a float a `.`, an exponent, `inf` and `nan`: as an `int64`, `' 12 '`, `'1_000'` and `'2.5'` are null. `astype` reads as pandas does, with Python's `int()` and `float()`: spaces around the number and `_` between digits are allowed, and `'2.5'` as an integer fails the query; so do digits of other scripts (`'٣'`), which pandas reads. The last rows of the output are `raw.csv` read as polars reads it.
- There is no `komira.to_numeric` yet, and `astype` has no `errors="coerce"`: `probe_to_numeric.py` beside this page tries `komira.to_numeric(..., errors="coerce")` and must fail with the line in `probe_to_numeric.error.txt`. pandas picks `int64` or `float64` from the data, which a plan cannot do before it runs, so the type it answers is still to be decided (komira-ai/komira#2402). The day it runs, this page's check goes red, and the page and the catalogue status change with it.

## Related

- [How do I change a column's data type?](../12-change-column-data-type/page.md) (rank 12, works)
- [How do I replace specific values such as 'N/A' with null?](../55-replace-values-with-null/page.md) (rank 55, partial)
- How do I find and fill missing values? (rank 6, works; no page yet)
- [How do I validate data: nulls, uniqueness, ranges?](../59-validate-data-nulls-uniqueness-ranges/page.md) (rank 59, works)
