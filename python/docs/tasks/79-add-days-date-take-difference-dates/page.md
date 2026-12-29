# How do I add days to a date or take the difference between dates?

Take the difference of two date columns and count its days, and add a `datetime.timedelta` to a date column: in the polars-shaped frame `(b - a).dt.total_days()` and `a + timedelta(days=7)`, in the pandas-shaped frame `(df["b"] - df["a"]).dt.days`.

The program is [example.py](example.py). komira's tests run it against the built wheel and hold what it prints to [expected_output.txt](expected_output.txt), byte for byte.

## Notes

- In the polars-shaped frame a date less a date is a duration, whose `.dt.total_days()` counts whole days (negative when the second date is the earlier), and a date plus a `timedelta` of whole days stays a date.
- The pandas-shaped frame (`komira.read_csv`) takes the difference the same way, `(df["ship_date"] - df["order_date"]).dt.days`, but a date plus a `timedelta` there is a timestamp at midnight, as pandas gives; this page adds the days in the polars-shaped frame.
- In both frames a timestamp less a timestamp of the same unit is a duration of that unit, which also compares with a `datetime.timedelta` of whole units.

## Related

- How do I compute a rolling average? (rank 76, works)
- How do I compare each row with the previous row (lag, lead, change)? (rank 77, works)
- How do I group by month or week? (rank 80, works)
- How do I convert time zones? (rank 78, gap; no page yet)
