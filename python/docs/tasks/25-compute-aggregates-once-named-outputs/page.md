# How do I compute several aggregates at once with named outputs?

List the aggregates in one `SELECT` and name each with `AS`, or call `agg(name=("column", "function"))` on a pandas-shaped frame, grouped or not.

The program is [example.py](example.py). komira's tests run it against the built wheel and hold what it prints to [expected_output.txt](expected_output.txt), byte for byte.

## Notes

- In SQL, `count(*)`, `sum`, `min`, `max`, `avg` and `count(DISTINCT ...)` can sit side by side in one `SELECT`; add `GROUP BY` for one row per group.
- `sum` of an integer column comes back as a decimal in SQL (`Decimal('655')`) and as an integer on the pandas-shaped frame. `CAST(sum(x) AS BIGINT)` is refused today: a function wrapping an aggregate is not lowered yet.
- On the frame the output name is the keyword and the pair is `("column", "function")`, with the function a name such as `"sum"`, `"count"`, `"min"`, `"max"` or `"mean"`. `NamedAgg` is refused: use the tuple.
- Rows come back in no promised order unless the query sorts them: add `ORDER BY` or `sort_values`.

## Related

- [How do I compute summary statistics of a column?](../24-compute-summary-statistics-column/page.md) (rank 24, partial)
- How do I group by a column and sum another column? (rank 4, works; no page yet)
- [How do I count rows per group?](../35-count-rows-per-group/page.md) (rank 35, works)
