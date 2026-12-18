# How do I cross join two tables?

Use `merge(how="cross")` on a pandas-shaped frame: every row of one table is paired with every row of the other.

The program is [example.py](example.py). komira's tests run it against the built wheel and hold what it prints to [expected_output.txt](expected_output.txt), byte for byte.

## Notes

- The result has as many rows as the two tables multiplied: 3 sizes by 2 colors is 6 rows. A cross join of two large tables is very large, so filter first or ask whether a join on a key is what you want.
- A cross join takes no keys: `merge(how="cross")` refuses `on`, `left_on` and `right_on`.
- When both frames have a column of one name, `merge(how="cross")` keeps both and suffixes them `_x` and `_y`, as pandas does; the example uses distinct names so none is renamed.
- Rows come back in no promised order unless the frame is sorted: add `sort_values`.

## Related

- How do I match each row to the nearest earlier timestamp (as-of join)? (rank 72, gap; no page yet)
- How do I join on multiple columns? (rank 73, works)
- How do I join many tables in one query? (rank 74, works)
- How do I join where a value falls between two bounds? (rank 75, works)
