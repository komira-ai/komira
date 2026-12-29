# How do I extract year, month and weekday from a date column?

`year(d)`, `month(d)` and `isodow(d)` (Monday is 1, Sunday 7) read the parts of a date column, and `dayname(d)` and `monthname(d)` give the weekday and the month as a name.

The statements are [example.sql](example.sql), and [expected_output.txt](expected_output.txt) is what the SQL shell, `komira-sql` ([src/sql_shell](../../../../src/sql_shell/README.md#the-program)), prints for them: komira's tests run them with it and hold its output to that file, byte for byte.

To run the statements:

1. Save [example.sql](example.sql) in an empty folder.
2. In that folder, run `komira-sql -f example.sql`.

## Notes

- `dayname` and `monthname` give English names whatever the locale, as DuckDB's do: `Monday` to `Sunday` and `January` to `December`. A timestamp gives the name of its date, and a NULL date gives NULL.
- A CSV column whose every value is `YYYY-MM-DD` is read as a date, so no conversion is needed first.
- The weekday number depends on the spelling: `isodow` counts Monday as 1 and Sunday as 7, while `dayofweek` (also `weekday`) counts Sunday as 0 and Saturday as 6. Row 3 is a Sunday and shows both.
- `quarter`, `dayofyear` and `week` read a date too, and for a timestamp column `hour`, `minute` and `second`. Every part is an integer.
- Rows come back in no promised order unless the query sorts them, so every query that returns more than one row ends in `ORDER BY`.

## Related

- [How do I parse strings into dates?](../23-parse-strings-dates/page.md) (rank 23)
- [How do I resample a time series to daily, weekly or monthly?](../38-resample-time-series-daily-weekly-monthly/page.md) (rank 38)
- [How do I add days to a date or take the difference between dates?](../79-add-days-date-take-difference-dates/page.md) (rank 79)
- How do I filter rows by a date range? (rank 83)
