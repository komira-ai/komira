# How do I extract part of a string with a regex?

Call `Series.str.extract(pattern, expand=False)` on a pandas-shaped frame, with the part you want inside one pair of parentheses.

The program is [example.py](example.py). komira's tests run it against the built wheel and hold what it prints to [expected_output.txt](expected_output.txt), byte for byte.

## Notes

- A string the pattern does not match gives an empty string `''`, where pandas gives `NaN`. Row 3 (`'no email'`) of expected_output.txt shows it.
- `str.extract(pat, expand=False)` takes a pattern with exactly one capture group and returns it as a column; a pattern with several groups is refused by name there. `str.extract(pat)` (`expand=True`) returns a frame with a column per group, up to nine ([rank 44](../44-split-string-column-columns/page.md)). Python `re` flags (`flags=`) are refused by name.
- To keep only the rows that match, filter with `str.contains` on the frame.

## Related

- [How do I filter rows where a text column contains a substring?](../41-filter-rows-text-column-contains-substring/page.md) (rank 41, works)
- [How do I lowercase, trim and replace text in a column?](../42-lowercase-trim-replace-text-column/page.md) (rank 42, works)
- [How do I split a string column into several columns?](../44-split-string-column-columns/page.md) (rank 44, partial)
