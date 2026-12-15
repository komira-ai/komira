# How do I concatenate (stack) tables with the same columns?

Use `UNION ALL` in SQL, `komira.concat([...])` on pandas-shaped frames, or `komira.pl.concat([...])` on polars-shaped frames; each puts the rows of one table after the rows of the other.

The program is [example.py](example.py). komira's tests run it against the built wheel and hold what it prints to [expected_output.txt](expected_output.txt), byte for byte.

## Notes

- `UNION ALL` keeps every row; `UNION` drops duplicate rows. `INTERSECT` and `EXCEPT` work too. Put the column list in the same order in every `SELECT`: the columns of a set operation match by position, not by name.
- DuckDB's `UNION ALL BY NAME` (match columns by name) is not parsed: it fails with a syntax error. Name the columns in the same order in each `SELECT` instead.
- A `SELECT` that mixes `*` with other items, such as `SELECT 'jan', * FROM jan`, is refused; list the columns, as the tagged query of example.py does.
- `komira.concat` and `komira.pl.concat` need frames with the same columns and the same types. A frame with the same columns in another order is reordered by `komira.concat`; `komira.pl.concat` refuses it, so select the columns in one order first. Neither fills a missing column with null: that is refused with a message naming the column, where pandas would fill it with NaN.
- A frame has no row index, so `ignore_index`, `keys`, `axis=1` and `verify_integrity` of pandas have no use here (`ignore_index` is accepted and does nothing; the others are refused by name). The rows of a concatenation come back in no promised order: sort before printing, as the example does.
- Polars' `how="diagonal"` and `DataFrame.vstack`, and the removed pandas `DataFrame.append`, are not offered.
- To stack many files with one name pattern, see the related task below.
- `komira.concat` is newer than the PyPI release 0.1.1623.

## Related

- [How do I read many files matching a pattern into one table?](../19-read-many-files-matching-pattern-table/page.md) (rank 19, partial)
- [How do I remove duplicate rows?](../13-remove-duplicate-rows/page.md) (rank 13, works)
- [How do I rename columns?](../16-rename-columns/page.md) (rank 16, works)
- [How do I join two tables on a key?](../10-join-two-tables-on-key/page.md) (rank 10, works)
