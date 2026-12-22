# How do I join on multiple columns?

Name every key: `merge(on=["x", "y"])` on the pandas-shaped frame, `join(on=["x", "y"])` on the polars-shaped one.

The program is [example.py](example.py). komira's tests run it against the built wheel and hold what it prints to [expected_output.txt](expected_output.txt), byte for byte.

## Notes

- A row joins only when every key matches: `west` / `pear` has no price and `north` / `apple` has no sale, so neither is in the answer. Joining on `region` alone would pair every `east` sale with every `east` price.
- All four lines answer the same rows with the columns `region`, `product`, `units`, `price`: a key named alike on both sides appears once in `merge` and `join`, and a column selection such as `merged[[...]]` lists the columns you choose.
- A row whose key is NULL matches nothing; unlike pandas, `merge` does not pair NULL keys with each other.
- A join returns rows in no promised order: add `sort_values`, `sort=True` or `sort`.
- Keys with different names: `merge(left_on=[...], right_on=[...])` and `join(left_on=[...], right_on=[...])`.

## Related

- How do I join two tables on a key? (rank 10, works; no page yet)
- [How do I left join and keep unmatched rows?](../36-left-join-keep-unmatched-rows/page.md) (rank 36, works)
- How do I cross join two tables? (rank 71, works)
- How do I join many tables in one query? (rank 74, works)
- How do I join where a value falls between two bounds? (rank 75, works)
