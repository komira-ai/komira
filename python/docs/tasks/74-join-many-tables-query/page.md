# How do I join many tables in one query?

Chain `merge` calls on a pandas-shaped frame; each step joins one more table to the result so far.

The program is [example.py](example.py). komira's tests run it against the built wheel and hold what it prints to [expected_output.txt](expected_output.txt), byte for byte.

## Notes

- Every `merge` after the first joins a frame to the result so far, so the tables can form a chain (orders, customers, regions) or a star (orders with products).
- In the frame, `merge` joins on the column the two sides share; give `on=` the key of each step. A column both sides hold that is not a key gets the suffixes `_x` and `_y`, so name distinct columns or pass `suffixes=`.
- A join matches a NULL key to nothing (not as pandas does).
- A join promises no row order: sort the answer with `sort_values`.

## Related

- How do I join two tables on a key? (rank 10, works; no page yet)
- [How do I left join and keep unmatched rows?](../36-left-join-keep-unmatched-rows/page.md) (rank 36, works)
- How do I join on multiple columns? (rank 73, works)
- How do I cross join two tables? (rank 71, works)
- How do I join where a value falls between two bounds? (rank 75, works)
