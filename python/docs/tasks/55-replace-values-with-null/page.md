# How do I replace specific values such as 'N/A' with null?

On the pandas-shaped frame, `df.replace([...], None)` turns the placeholder spellings into null, and `s.replace(value, None)` does one column, and `s.mask(cond)` makes the values where a condition holds missing; on a polars-shaped frame, `when(column.is_in([...])).then(None).otherwise(column)` does it; in SQL, `NULLIF(column, value)` does it for a numeric column.

The program is [example.py](example.py). komira's tests run it against the built wheel and hold what it prints to [expected_output.txt](expected_output.txt), byte for byte.

## Notes

- `df.replace(list, None)` changes every column whose type can hold a listed value and leaves the others as they are, with their types: the text spellings meet only the text columns. `df.replace({"score": -1}, None)` names a column's own values; `{old: new}` and `{column: {old: new}}` with no value map old to new. The forms and what matches are pandas 3's; a replacement that would change a column's type (text into a number column) is refused by name.
- `is_in` takes the whole list of placeholder spellings at once, and the same `when` expression runs over each column in a loop. Matching is exact in every form, so `N/A` and `n/a` are listed separately.
- After the replacement the values are real nulls: the frame's `mean()` and `avg(NULLIF(score, -1))` skip them.
- In SQL, `NULLIF` and `CASE ... THEN NULL` over a text column are refused today with a named error, so only a numeric column can be cleaned in SQL; the text columns use the polars-shaped form: komira-ai/komira#2401.
- `read_csv` takes no `na_values=`, so the spellings are read as text and replaced after: komira-ai/komira#2401. On the pandas-shaped frame `s.mask(score == -1)` is missing where the condition holds and `s.where(score != -1)` is missing where it does not; a missing condition is not true, so `where` puts the other value there and `mask` keeps the value. The example checks both against the `NULLIF` rows, and the mean of the masked column against `avg(NULLIF(score, -1))`.

## Related

- How do I find and fill missing values? (rank 6, works; no page yet)
- [How do I convert a column to numbers, turning bad values into null?](../60-convert-column-to-numbers/page.md) (rank 60, partial)
- [How do I validate data: nulls, uniqueness, ranges?](../59-validate-data-nulls-uniqueness-ranges/page.md) (rank 59, works)
- How do I add a column with if/else (case when) logic? (rank 30, works; no page yet)
