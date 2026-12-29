# How do I split events into sessions by time gap?

Sort the events by user and time, flag the ones more than 30 minutes after the user's previous event, and number the sessions with a running sum of the flag per user. On the pandas-shaped frame, use `groupby("user_id")["ts"].diff()` (a timedelta), a comparison with `datetime.timedelta(minutes=30)` and `groupby(...).cumsum()`; on the polars-shaped one, `shift().over("user_id")` and a timestamp less a timestamp.

The program is [example.py](example.py). komira's tests run it against the built wheel and hold what it prints to [expected_output.txt](expected_output.txt), byte for byte.

## Notes

- The gap is compared with `datetime.timedelta(minutes=30)` by `>`, so a gap of exactly 30 minutes stays in the session (user 2, 12:00:00 to 12:30:00) and one second more starts a new one (user 2, 13:00:01).
- Each step is its own column: the gap, the 1/0 flag `is_new`, and its running sum `session_no`.
- The timestamps must be a timestamp column, as Parquet and Arrow give. A CSV file with `YYYY-MM-DD HH:MM:SS` text reads that column as text.
- The first event of each user has no previous event (the gap is missing), so it starts session 1.
- Sessions are numbered per user from 1.
- On the frames, `shift` and `diff` of a timestamp column read the frame's sort (here user and time), and `diff`, or a timestamp less a timestamp, is a duration of the column's unit (a `timedelta` in Python), compared with a `datetime.timedelta` of whole units. The frame forms run on sorted frames only: a frame that is not sorted has no row order, and `shift` and `diff` refuse it by name.
- The last frame form in `example.py` takes the seconds first, `(df["ts"] - datetime(2026, 9, 1)).dt.total_seconds()`, a float. After `sort_values(["user_id", "secs"])`, `diff` of the seconds is the gap and `diff` of `user_id` marks a user's first row, and `groupby("user_id")["is_new"].cumsum()` numbers the sessions.

## Related

- How do I compare each row with the previous row (lag, lead, change)? (rank 77, works; no page yet)
- [How do I compute a running total per group?](../48-compute-running-total-per-group/page.md) (rank 48, works)
- [How do I rank rows within a group?](../49-rank-rows-within-group/page.md) (rank 49, works)
- How do I filter rows by a date range? (rank 83, works)
- How do I add days to a date or take the difference between dates? (rank 79, partial; no page yet)
- [How do I read a Parquet file?](../15-read-parquet-file/page.md) (rank 15, works)
