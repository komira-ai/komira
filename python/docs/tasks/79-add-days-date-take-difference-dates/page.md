# How do I add days to a date or take the difference between dates?

Take the difference in days with `date_diff('day', a, b)` in SQL, and add days to a date by adding a `datetime.timedelta` to the date once the rows are Python values.

The program is [example.py](example.py). komira's tests run it against the built wheel and hold what it prints to [expected_output.txt](expected_output.txt), byte for byte.

## Notes

- `date_diff('day', a, b)` counts the day boundaries crossed from `a` to `b`, so it is negative when `b` is before `a`; `'week'`, `'month'`, `'year'` and the units below a day work the same way, and `date_sub` counts complete units instead. Both take two dates or two timestamps, as columns or literals, and answer an integer (NULL when either is NULL). `datediff` is another spelling of `date_diff`.
- Adding days inside SQL: `DATE '2024-03-01' + INTERVAL '30' DAY` (units day, week, month, year) is folded to a date when the query is bound. This page's program adds the days in Python (a `timedelta` in `example.py`); a frame form that shifts a date column (a timedelta or an offset) is not built yet.
- There is no interval value in a query, so `date - date` giving an interval is not available: use `date_diff`.
- In the pandas-shaped frame (`komira.read_csv`) a timestamp less a timestamp of the same unit is a duration of that unit, which compares with a `datetime.timedelta`, but komira's duration has no `.dt.total_seconds`, `.dt.days` or the other timedelta accessors: they are refused by name, so take the difference with `date_diff` in SQL.

## Related

- How do I compute a rolling average? (rank 76, works)
- How do I compare each row with the previous row (lag, lead, change)? (rank 77, works)
- How do I group by month or week? (rank 80, works)
- How do I convert time zones? (rank 78, gap; no page yet)
