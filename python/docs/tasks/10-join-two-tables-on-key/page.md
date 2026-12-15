# How do I join two tables on a key?

Write `JOIN ... ON` in SQL, or call `df.merge(other, on="key")` on a pandas-shaped frame or `lf.join(other, on="key")` on a polars-shaped one, and sort the result, since a join has no row order.

The program is [example.py](example.py). komira's tests run it against the built wheel and hold what it prints to [expected_output.txt](expected_output.txt), byte for byte.

## Notes

- `JOIN` is an inner join. SQL also has `LEFT JOIN`, `RIGHT JOIN`, `FULL JOIN` and `CROSS JOIN`; where no row matches, the other side's columns are NULL (`None` in Python).
- `merge` takes `how="inner"` (the default), `"left"`, `"right"`, `"outer"` or `"cross"`. Name keys that differ between the tables with `left_on=` and `right_on=`; with no key named, the columns both frames have are the keys.
- A key named alike in both frames appears once in the answer. Every other name both frames have is suffixed: `_x` and `_y` by default, or the pair you pass as `suffixes=`. The polars-shaped `join` suffixes the right frame's name with `suffix`, `_right` by default, so the `city` of `customers` would be `city_right`.
- A join gives rows in no promised order. Sort them with `ORDER BY`, `sort_values` or `sort`, using keys that leave no ties among the rows you print; `merge(..., sort=True)` sorts by the key.
- A NULL key matches nothing, in SQL and in `merge` alike. pandas matches a missing key to another missing key; komira does not.
- Both frames must be on one session: read them with the same `session=`, or with neither. `df.join(other)` is refused because it joins on the index: `DataFrame.join joins on the index, which komira frames do not have; use merge(other, on=...)`. `merge` also refuses the index arguments, `indicator` and `validate`; use `df[df["k"].isin(other["k"])]` for a semi join and `df[~df["k"].isin(other["k"])]` for an anti join.

## Related

- [How do I left join and keep unmatched rows?](../36-left-join-keep-unmatched-rows/page.md) (rank 36, works)
- How do I join on multiple columns? (rank 73, works; no page yet)
- [How do I find rows in A that are not in B (anti-join)?](../69-anti-join-rows-in-a-not-in-b/page.md) (rank 69, works)
- How do I join many tables in one query? (rank 74, works; no page yet)
