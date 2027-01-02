# How do I compute a rolling average?

Pair each day with the days of its window, with `join_where` of the frame and a renamed copy of it, and average the paired values per day with `group_by(...).agg(col("w_sales").mean())`. polars' `rolling_mean` is not in the Mojo package yet, so this page is partial.

The whole program is [example.mojo](example.mojo), and what it prints is [expected_output.txt](expected_output.txt): every change to komira runs it and compares what it prints with that file byte for byte.

## Notes

- It needs the Mojo package `komira`, which runs the frame through the komira engine's shared library. The example uses its polars-shaped frame; it passes no SQL text.
- The window of a day is the day and the two before it: the conditions `col("w_day") <= col("day_no")` and `col("w_day") >= col("day_no") - 2`. The first days average over the days there are, as SQL's `avg(...) OVER (ORDER BY day_no ROWS BETWEEN 2 PRECEDING AND CURRENT ROW)` does.
- `count()` beside the mean says how many days each average read; keeping the rows where it is 3 averages over full windows only, as polars' `rolling_mean(window_size=3)` does, which gives NULL until the window is full.
- The window here is a range of day numbers, not a count of rows: with a day missing, it reads fewer rows, as polars' `rolling(index_column="day_no", period="3i")` does, where SQL's `ROWS` window reads the two rows before whatever their days.
- `group_by("day_no", "sales")` gives one row per day only while no two rows share a day; give the file a column that tells the rows apart if two can.
- What is missing is a rolling window: `col("sales").rolling_mean(window_size=3)` has no Mojo counterpart (komira-ai/komira#3107). The self-join compares every pair of days, so its work grows with the square of the row count. There is no probe beside this page, because a probe must compile and a call of a method the package does not have does not.
- The mean is a Float64. Rows come back in no promised order, so the example sorts before it prints.

## Related

- [How do I compute a running total per group?](../48-compute-running-total-per-group/page.md) (rank 48, partial)
- [How do I compare each row with the previous row (lag, lead, change)?](../77-compare-row-previous-row/page.md) (rank 77, partial)
- [How do I group by month or week?](../80-group-month-week/page.md) (rank 80)
