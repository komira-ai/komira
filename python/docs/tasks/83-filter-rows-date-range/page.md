# How do I filter rows by a date range?

Compare the date column with `DATE '...'` literals in `WHERE` (`BETWEEN` keeps both ends; `>=` with `<` leaves the end out), or compare a pandas-shaped column with `datetime.date` values, or call its `between`.

The program is [example.py](example.py). komira's tests run it against the built wheel and hold what it prints to [expected_output.txt](expected_output.txt), byte for byte.

## Notes

- A CSV column whose every value is `YYYY-MM-DD` reads as a DATE (`date32`), and comes back to Python as `datetime.date`.
- `BETWEEN a AND b` means `>= a AND <= b`, so both ends are kept. The half-open form `>= start AND < next_start` has no end to get wrong when a range runs to the end of a day or a month.
- `DATE '...' + INTERVAL '7' DAY` is worked out when the query is prepared, so the date it starts from is a literal, as in the example.
- `Series.between(left, right)` on the pandas-shaped frame keeps both ends, as `BETWEEN` does; `inclusive="left"` is the half-open range, and `"right"` and `"neither"` the others. A missing date is missing, not False as in pandas, so a filter drops it. The example checks both against the SQL rows. Two comparisons joined with `&`, each side in parentheses, do the same.
- Rows come back in no promised order unless the query sorts them: add `ORDER BY` or `sort_values`.

## Related

- How do I select columns and filter rows? (rank 2, works)
- [How do I extract year, month and weekday from a date column?](../39-extract-year-month-weekday-date-column/page.md) (rank 39, partial)
- How do I add days to a date or take the difference between dates? (rank 79, partial; no page yet)
- How do I group by month or week? (rank 80, works)
