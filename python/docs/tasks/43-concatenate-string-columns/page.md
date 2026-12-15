# How do I concatenate string columns?

On the pandas-shaped frame, `+` joins string columns and text row by row, and `Series.str.cat` joins a column with others and a separator; a missing value gives a missing result, as in pandas. On the polars-shaped frame, `concat_str` does the same and can skip a missing value.

The program is [example.py](example.py). komira's tests run it against the built wheel and hold what it prints to [expected_output.txt](expected_output.txt), byte for byte.

## Notes

- `+` on string Series and `str.cat(others, sep=...)` give a missing value where any side is missing, as pandas does. The CSV reader reads Bo's empty middle field as missing, so his `full` is `None`.
- `str.cat`'s `na_rep` puts the given text in place of a missing value, so Bo's `full_or_dash` is `'Bo - Lee'`.
- `others` is a Series of the same frame, or a list of them. `str.cat()` with no `others` would reduce a whole column to one string, and is refused by name.
- `+` of a string Series and a number raises `TypeError`, as in pandas. Convert the number to text first.
- On the polars-shaped frame `+` and `concat_str` also give a missing value where any part is missing; `concat_str(..., ignore_nulls=True)` skips a missing part, which is why Bo's name in expected_output.txt has no double space.

## Related

- [How do I filter rows where a text column contains a substring?](../41-filter-rows-text-column-contains-substring/page.md) (rank 41, works)
- [How do I lowercase, trim and replace text in a column?](../42-lowercase-trim-replace-text-column/page.md) (rank 42, works)
- [How do I split a string column into several columns?](../44-split-string-column-columns/page.md) (rank 44, partial)
