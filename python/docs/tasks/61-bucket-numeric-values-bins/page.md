# How do I bucket numeric values into bins?

On a pandas-shaped frame, `komira.cut` labels the ranges of a list of edges, and `//` and `%` give bins of equal width; on a polars-shaped one, `when(...).then(...).otherwise(...)` labels each range.

The program is [example.py](example.py). komira's tests run it against the built wheel and hold what it prints to [expected_output.txt](expected_output.txt), byte for byte.

## Notes

- `komira.cut(series, edges, right=False, labels=[...])` takes a list of edges, `float("-inf")` and `float("inf")` open ends included, and one label per range; a value in no range, or missing, is missing. Without `right=False` a range holds its upper edge, as in pandas. It does not find edges from a count (`bins=3`) or label with intervals (`labels=None`): both are refused by name.
- `%` and `//` on a Series are Python's remainder and floor division, so `score - score % 20` and `score // 20 * 20` are the same bin start; the example checks that the two give the same counts. Both keep integers integer: `/` answers a float, so `score / 20 * 20` is not a bin start.
- The polars-shaped `when` tests its branches in order and takes the first that holds, so write the highest range first. A row that matches none takes the `otherwise` value; a missing score matches no `>=` test.
- The polars-shaped `otherwise` is required. Wrap the labels in `pl.lit`: polars reads a bare string in `then` as a column name, so the same code then runs on polars too.
- Sort the counts (`sort_values("lo")`): the rows of a `groupby` come back in no promised order.

## Related

- How do I count the rows of a table? (rank 62, works)
- [How do I add a new column computed from other columns?](../3-add-computed-column/page.md) (rank 3, works)
- [How do I detect outliers?](../56-detect-outliers/page.md) (rank 56, works)
- How do I convert a column to numbers, turning bad values into null? (rank 60, works; no page yet)
