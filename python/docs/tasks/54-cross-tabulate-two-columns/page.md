# How do I cross-tabulate two columns?

Count the rows per pair of values: `komira.crosstab(df["team"], df["priority"])` gives the table form on the pandas-shaped frame, `group_by` on both columns gives the long form, and one `when`/`then`/`otherwise` sum per value of the second column gives the table form on the polars-shaped frame.

The program is [example.py](example.py). komira's tests run it against the built wheel and hold what it prints to [expected_output.txt](expected_output.txt), byte for byte.

## Notes

- `komira.crosstab(df["team"], df["priority"])` counts the rows of each pair: one row per team, one column per priority, 0 for a pair that never occurs. The priorities are found from the data by a small query at the call (at most 10,000 distinct values), and the frame it returns reads the file again when it runs. Both arguments must be columns of one frame. `values` with an `aggfunc` aggregates a column instead of counting; `margins`, `normalize`, `rownames` and `colnames` are refused by name.
- The long form lists only the pairs that occur, one row each with the count `n`: `group_by("team", "priority")` with `pl.len()` on the polars-shaped frame, `groupby(["team", "priority"]).agg(n=("priority", "count"))` on the pandas-shaped frame. Both are sorted by team and priority.
- The `when`/`then`/`otherwise` form writes out the values of the second column in the program; komira does not discover them from the data. Each sum adds 1 for a row of that value and 0 for any other row, so a pair that never occurs sums to 0.

## Related

- [How do I make a pivot table?](../51-make-pivot-table/page.md) (rank 51, works)
- [How do I reshape long data to wide?](../53-reshape-long-data-wide/page.md) (rank 53, works)
- How do I count how many times each value appears? (rank 9, works; no page yet)
- [How do I count rows per group?](../35-count-rows-per-group/page.md) (rank 35, works)
