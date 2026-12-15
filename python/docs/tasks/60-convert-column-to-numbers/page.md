# How do I convert a column to numbers, turning bad values into null?

On a polars-shaped frame, `pl.col(name).cast("int64", strict=False)` (or `"float64"`) turns text into numbers and every value that is not a number into null.

The program is [example.py](example.py). komira's tests run it against the built wheel and hold what it prints to [expected_output.txt](expected_output.txt), byte for byte.

## Notes

- Empty fields and text such as `oops` or `n/a` become null; the converted column aggregates like any number column, skipping the nulls.
- Without `strict=False`, and in the pandas-shaped `astype`, a value that is not a number fails the query. `astype` has no `errors="coerce"` and there is no `komira.to_numeric`: `probe_to_numeric.py` beside this page tries `komira.to_numeric(..., errors="coerce")` and must fail with the line in `probe_to_numeric.error.txt`. The day it runs, this page's check goes red, and the page and the catalogue status change with it.
- SQL has no way to do this today: `TRY_CAST` is refused by name, and `CAST` from text to a number is refused too. Both are komira-ai/komira#2402.

## Related

- [How do I change a column's data type?](../12-change-column-data-type/page.md) (rank 12, works)
- [How do I replace specific values such as 'N/A' with null?](../55-replace-values-with-null/page.md) (rank 55, partial)
- How do I find and fill missing values? (rank 6, works; no page yet)
- [How do I validate data: nulls, uniqueness, ranges?](../59-validate-data-nulls-uniqueness-ranges/page.md) (rank 59, works)
