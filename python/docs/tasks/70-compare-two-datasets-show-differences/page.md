# How do I compare two datasets and show the differences?

Merge the two tables on their key with `how="outer"` and keep the rows with no partner or with different values; or ask each question on its own, with `isin` for rows only in one side and an inner `merge` for changed values.

The program is [example.py](example.py). komira's tests run it against the built wheel and hold what it prints to [expected_output.txt](expected_output.txt), byte for byte.

## Notes

- `merge(how="outer")` takes the key of the side that has one. A side's value is missing where the key was not in that side, so `isna()` on it tells a removed row from an added one, and `mask` names the kind of difference.
- `!=` is missing, not true, when either value is missing, so a row whose value is missing on one side only is not reported as changed, where pandas would report it.
- `merge(indicator=True)` is refused (`UnsupportedOperation`), so the column saying which side a row came from is not available: test each side's value with `isna()`, or use `isin` as `example.py` does.
- `DataFrame.compare` and `DataFrame.equals` are not defined; the merge on the key and a column comparison replace them.
- Results have no row order unless sorted, so the example sorts every answer.

## Related

- How do I find rows in A that are not in B (anti-join)? (rank 69, works)
- [How do I join two tables on a key?](../10-join-two-tables-on-key/page.md) (rank 10, works)
- [How do I left join and keep unmatched rows?](../36-left-join-keep-unmatched-rows/page.md) (rank 36, works)
- How do I join on multiple columns? (rank 73, works)
