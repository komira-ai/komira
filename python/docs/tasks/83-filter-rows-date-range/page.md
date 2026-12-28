# How do I filter rows by a date range?

On the pandas-shaped frame, call the date column's `between` with two `datetime.date` values (it keeps both ends; `inclusive="left"` leaves the end out), or compare the column with `datetime.date` values and join the comparisons with `&`.

The program is [example.py](example.py). komira's tests run it against the built wheel and hold what it prints to [expected_output.txt](expected_output.txt), byte for byte.

## Notes

- A CSV column whose every value is `YYYY-MM-DD` reads as a DATE (`date32`), and comes back to Python as `datetime.date`.
- `Series.between(left, right)` means `>= left` and `<= right`, so both ends are kept; `inclusive="left"` is the half-open range `>= start` and `< next_start`, and `"right"` and `"neither"` the others. The half-open form has no end to get wrong when a range runs to the end of a day or a month.
- The end of a range can be worked out in Python: `start + timedelta(days=7)` is a `datetime.date`, as in the example.
- A missing date is missing, not False as in pandas, so a filter drops it. Two comparisons joined with `&`, each side in parentheses, filter as `between` does.
- Rows come back in no promised order unless the frame is sorted: add `sort_values`.

## Related

- How do I select columns and filter rows? (rank 2, works)
- [How do I extract year, month and weekday from a date column?](../39-extract-year-month-weekday-date-column/page.md) (rank 39, works)
- How do I add days to a date or take the difference between dates? (rank 79, partial; no page yet)
- How do I group by month or week? (rank 80, works)
