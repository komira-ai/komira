# How do I left join and keep unmatched rows?

Use `merge(..., how="left")` on a pandas-shaped frame: every row of the left table stays, and the right table's columns are missing (null) where nothing matched.

The program is [example.py](example.py). komira's tests run it against the built wheel and hold what it prints to [expected_output.txt](expected_output.txt), byte for byte.

## Notes

- Order 13 belongs to customer 9, who is not in `customers`: a left join drops right rows with no left match. `how="outer"` (a full join) keeps the unmatched rows of both sides; `how="right"` keeps every order but drops Bo.
- To find the unmatched rows, filter the joined frame where a right-hand column is missing (`merged[merged["order_id"].isna()]`), or filter the left frame with `~df["key"].isin(other["key"])`. This release has no `merge(indicator=True)`, and it refuses it by name.
- `groupby(...).agg(n=(column, "count"))` counts the values that are not missing, so a customer with no order counts 0; `"size"` would count the joined row and give 1.
- A null key matches nothing (pandas matches null keys to each other, which komira does not).
- A join promises no row order: sort with `sort_values` (or `merge(sort=True)`) before reading rows.
- In `merge`, a key column named alike on both sides appears once; any other shared column name gets the `_x` and `_y` suffixes (`suffixes=` changes them). The right-hand integer columns come back with nulls, so they print as `None`.

## Related

- [How do I join two tables on a key?](../10-join-two-tables-on-key/page.md) (rank 10, works)
- [How do I count rows per group?](../35-count-rows-per-group/page.md) (rank 35, works)
- [How do I find rows in A that are not in B (anti-join)?](../69-anti-join-rows-in-a-not-in-b/page.md) (rank 69, works)
- [How do I join on multiple columns?](../73-join-multiple-columns/page.md) (rank 73, works)
