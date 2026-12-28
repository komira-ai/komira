# How do I group by month or week?

On a polars-shaped frame, cut the date down with `col("order_date").dt.truncate("1mo")` or `.dt.truncate("1w")`, group by that and sort it; on a pandas-shaped frame, add `.dt.year` and `.dt.month` as columns and group by them.

The program is [example.py](example.py). komira's tests run it against the built wheel and hold what it prints to [expected_output.txt](expected_output.txt), byte for byte.

## Notes

- `dt.truncate` of a date is a date: the first day of the month, or the Monday that starts the week (ISO weeks). `dt.truncate` of a timestamp stays a timestamp, cut to the start of the unit (midnight of the first day for month and week).
- `dt.truncate` takes `"1d"`, `"1w"` and `"1mo"`; a multiple such as `"2w"` or another unit is refused by name. `group_by_dynamic("order_date", every="1mo")` groups by the same cut, under the column's own name.
- A polars-shaped `group_by` takes column names, so the cut date is added with `with_columns(...alias(...))` first. It promises no row order, so the answer is sorted with `.sort(...)`.
- The pandas-shaped frame has no `.dt.week` and no `.dt.to_period`: group by `.dt.year` and `.dt.month` as `example.py` does, or bucket the rows by week or month with `df.resample("W", on="sold_on")` or `df.resample("MS", on="sold_on")` (pandas labels a week by its Sunday; see [rank 38](../38-resample-time-series-daily-weekly-monthly/page.md)).
- A pandas-shaped `groupby` sorts by its keys.

## Related

- How do I compute a rolling average? (rank 76, works)
- How do I compare each row with the previous row (lag, lead, change)? (rank 77, works)
- How do I add days to a date or take the difference between dates? (rank 79, partial)
