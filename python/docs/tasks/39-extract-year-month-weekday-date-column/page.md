# How do I extract year, month and weekday from a date column?

Call `year(d)`, `month(d)` and `isodow(d)` in SQL, or read `.dt.year`, `.dt.month` and `.dt.weekday` of a date column on a pandas-shaped frame; `.dt.day_name()` and `.dt.month_name()` give the weekday and the month as a name.

The program is [example.py](example.py). komira's tests run it against the built wheel and hold what it prints to [expected_output.txt](expected_output.txt), byte for byte.

## Notes

- A CSV column whose every value is `YYYY-MM-DD` is read as a date, so no conversion is needed first.
- The weekday number depends on the spelling: SQL `isodow` counts Monday as 1 and Sunday as 7, while `.dt.weekday` (also `.dt.dayofweek`) counts Monday as 0, as pandas does. SQL `dayofweek` counts Sunday as 0.
- `.dt` also has `quarter`, `day` and `dayofyear`, and for a timestamp column `hour`, `minute` and `second`. Every part is an int64 column, except the names, which are string columns.
- The example sorts by `id`; `ORDER BY d` and `sort_values("d")` sort by the date, earliest first, with NULLs last.
- The names are English, as pandas' default and DuckDB's `dayname` and `monthname` are: `Monday` to `Sunday` and `January` to `December`. `.dt.day_name(locale=...)` and `.dt.month_name(locale=...)` are refused, since there is no other language to give. A missing date gives a missing name, and a timestamp gives the name of its date.

## Related

- [How do I parse strings into dates?](../23-parse-strings-dates/page.md) (rank 23, partial)
- [How do I add days to a date or take the difference between dates?](../79-add-days-date-take-difference-dates/page.md) (rank 79, partial)
- [How do I group by month or week?](../80-group-month-week/page.md) (rank 80, works)
- [How do I filter rows by a date range?](../83-filter-rows-date-range/page.md) (rank 83, works)
