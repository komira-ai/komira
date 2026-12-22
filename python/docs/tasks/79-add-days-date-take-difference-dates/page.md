# How do I add days to a date or take the difference between dates?

Take the difference in days with `date_diff('day', a, b)` in SQL, and add days to a date by adding a `datetime.timedelta` to the date once the rows are Python values. The polars-shaped frame does both in the query: `(b - a).dt.total_days()` and `a + timedelta(days=7)`.

The program is [example.py](example.py). komira's tests run it against the built wheel and hold what it prints to [expected_output.txt](expected_output.txt), byte for byte.

## Notes

- `date_diff('day', a, b)` counts the day boundaries crossed from `a` to `b`, so it is negative when `b` is before `a`; `'week'`, `'month'`, `'year'` and the units below a day work the same way, and `date_sub` counts complete units instead. Both take two dates or two timestamps, as columns or literals, and answer an integer (NULL when either is NULL). `datediff` is another spelling of `date_diff`.
- Adding days inside SQL: `DATE '2024-03-01' + INTERVAL '30' DAY` (units day, week, month, year) is folded to a date when the query is bound. This page's program adds the days in Python (a `timedelta` in `example.py`).
- There is no interval value in a query, so `date - date` giving an interval is not available: use `date_diff`.
- In the polars-shaped frame a date less a date is a duration, whose `.dt.total_days()` counts whole days, and a date plus a `timedelta` of whole days stays a date. The pandas-shaped frame (`komira.read_csv`) takes the difference the same way, `(df["ship_date"] - df["order_date"]).dt.days`, but a date plus a `timedelta` there is a timestamp at midnight, as pandas gives. In both frames a timestamp less a timestamp of the same unit is a duration of that unit, which also compares with a `datetime.timedelta` of whole units.

## Related

- How do I compute a rolling average? (rank 76, works)
- How do I compare each row with the previous row (lag, lead, change)? (rank 77, works)
- How do I group by month or week? (rank 80, works)
- How do I convert time zones? (rank 78, gap; no page yet)
