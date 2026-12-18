# How do I cross-tabulate two columns?

Count the rows per pair of values: `GROUP BY` both columns for the long form, or one `count(CASE WHEN ...)` per value of the second column for the table form; `komira.crosstab(df["team"], df["priority"])` does the table form on the pandas-shaped frame.

The program is [example.py](example.py). komira's tests run it against the built wheel and hold what it prints to [expected_output.txt](expected_output.txt), byte for byte.

## Notes

- The `CASE` form writes out the values of the second column in the query; komira does not discover them from the data. A pair that never occurs counts 0.
- `count(CASE WHEN ... THEN 1 END)` ignores the rows where the condition is false, because `CASE` without `ELSE` gives NULL and `count` skips NULL.
- The long form lists only the pairs that occur; the table form also shows the pairs that do not, as 0.
- `komira.crosstab(df["team"], df["priority"])` counts the rows of each pair: one row per team, one column per priority, 0 for a pair that never occurs. The priorities are found from the data by a small query at the call (at most 10,000 distinct values), and the frame it returns reads the file again when it runs. Both arguments must be columns of one frame. `values` with an `aggfunc` aggregates a column instead of counting; `margins`, `normalize`, `rownames` and `colnames` are refused by name.

## Related

- [How do I make a pivot table?](../51-make-pivot-table/page.md) (rank 51, works)
- [How do I reshape long data to wide?](../53-reshape-long-data-wide/page.md) (rank 53, works)
- How do I count how many times each value appears? (rank 9, works; no page yet)
- [How do I count rows per group?](../35-count-rows-per-group/page.md) (rank 35, works)
