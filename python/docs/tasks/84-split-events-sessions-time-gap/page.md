# How do I split events into sessions by time gap?

Order each user's events, flag the ones more than 30 minutes after the user's previous event with `date_diff` and `lag`, and number the sessions with a running `sum` of the flag. On the pandas-shaped frame, sort by user and time and use `groupby("user_id")["ts"].diff()` (a timedelta), a comparison with `datetime.timedelta(minutes=30)` and `groupby(...).cumsum()`; on the polars-shaped one, `shift().over("user_id")` and a timestamp less a timestamp.

<!-- include example.py -->
```python
import datetime as dt

import pyarrow as pa
import pyarrow.parquet as pq

import komira
from komira import pl

# Events as (user, time), out of order. The times go into a Parquet file as
# a timestamp column: komira reads CSV datetimes as text, and date_diff
# needs timestamps.
events = [
    (1, dt.datetime(2026, 9, 1, 10, 30)),
    (1, dt.datetime(2026, 9, 1, 9, 0)),
    (1, dt.datetime(2026, 9, 1, 9, 25)),
    (1, dt.datetime(2026, 9, 1, 9, 10)),
    (1, dt.datetime(2026, 9, 1, 10, 31)),
    (2, dt.datetime(2026, 9, 1, 12, 0)),
    (2, dt.datetime(2026, 9, 1, 12, 30)),
    (2, dt.datetime(2026, 9, 1, 13, 0, 1)),
    (3, dt.datetime(2026, 9, 2, 8, 0)),
]
pq.write_table(
    pa.table(
        {
            "user_id": pa.array([u for u, _ in events], pa.int64()),
            "ts": pa.array([t for _, t in events], pa.timestamp("us")),
        }
    ),
    "events.parquet",
)

# A new session starts when the gap to the user's previous event is over 30
# minutes (1800 seconds). One CTE per step: seconds since a fixed start, the
# previous event's seconds, a 1/0 flag for "starts a session", and the running
# sum of the flag, which numbers the sessions.
SESSIONS = """
WITH a AS (
    SELECT user_id, ts, date_diff('second', TIMESTAMP '2026-09-01 00:00:00', ts) AS secs
    FROM events
), b AS (
    SELECT user_id, ts, secs,
           lag(secs) OVER (PARTITION BY user_id ORDER BY secs) AS prev_secs
    FROM a
), c AS (
    SELECT user_id, ts, secs,
           CASE WHEN prev_secs IS NULL OR secs - prev_secs > 1800 THEN 1 ELSE 0 END AS is_new
    FROM b
)
SELECT user_id, ts,
       sum(is_new) OVER (PARTITION BY user_id ORDER BY secs
                         ROWS BETWEEN UNBOUNDED PRECEDING AND CURRENT ROW) AS session_no
FROM c
ORDER BY user_id, ts
"""

with komira.Session() as s:
    s.register_parquet("events", "events.parquet")
    sessions = [(r["user_id"], r["ts"], r["session_no"]) for r in s.sql(SESSIONS).to_arrow().to_pylist()]
for user_id, ts, session_no in sessions:
    print(user_id, ts, session_no)

# pandas-shaped: the same steps as frame verbs on the frame sorted by user and
# time. groupby diff of the timestamps is a timedelta, compared with one; the
# running sum of the flag per user numbers the sessions.
df = komira.read_parquet("events.parquet").sort_values(["user_id", "ts"])
df["gap"] = df.groupby("user_id")["ts"].diff()
df["is_new"] = (df["gap"].isna() | (df["gap"] > dt.timedelta(minutes=30))).astype("int64")
df["session_no"] = df.groupby("user_id")["is_new"].cumsum()
rows = df[["user_id", "ts", "session_no"]].materialize().to_arrow().to_pylist()
assert [(r["user_id"], r["ts"], r["session_no"]) for r in rows] == sessions

# polars-shaped: shift reads the previous event's time per user, and a
# timestamp less a timestamp is a duration.
lf = pl.scan_parquet("events.parquet").sort("user_id", "ts")
lf = lf.with_columns(pl.col("ts").shift().over("user_id").alias("prev_ts"))
starts = pl.col("prev_ts").is_null() | (pl.col("ts") - pl.col("prev_ts") > dt.timedelta(minutes=30))
lf = lf.with_columns(pl.when(starts).then(1).otherwise(0).alias("is_new"))
lf = lf.with_columns(pl.col("is_new").cum_sum().over("user_id").alias("session_no"))
rows = lf.select("user_id", "ts", "session_no").collect().to_arrow().to_pylist()
assert [(r["user_id"], r["ts"], r["session_no"]) for r in rows] == sessions
```

Output:

<!-- include expected_output.txt -->
```text
1 2026-09-01 09:00:00 1
1 2026-09-01 09:10:00 1
1 2026-09-01 09:25:00 1
1 2026-09-01 10:30:00 2
1 2026-09-01 10:31:00 2
2 2026-09-01 12:00:00 1
2 2026-09-01 12:30:00 1
2 2026-09-01 13:00:01 2
3 2026-09-02 08:00:00 1
```

## Notes

- The gap is measured in seconds: `date_diff('second', <start>, ts)` counts whole seconds from a fixed start time, so a gap of exactly 1800 seconds stays in the session (user 2, 12:00:00 to 12:30:00) and 1801 seconds starts a new one (user 2, 13:00:01).
- Every step is its own CTE because a window function takes plain columns: `lag` reads `secs`, the `CASE` flag reads `prev_secs`, and the running `sum` reads the flag. `lag` runs on the seconds, which compare with a number of seconds.
- `ts - prev > INTERVAL '30 minutes'` is not served: komira has no interval value, only a date (a constant or a column) plus or minus a constant interval. Compare seconds as above.
- The timestamps must be a timestamp column, as Parquet and Arrow give. A CSV file with `YYYY-MM-DD HH:MM:SS` text reads that column as text, which `date_diff` refuses by name.
- The first event of each user has no previous event (`lag` is NULL), so it starts session 1.
- Sessions are numbered per user from 1. Sort the result with `ORDER BY`: rows come back in no promised order otherwise.
- On the frames, `shift` and `diff` of a timestamp column read the frame's sort (here user and time), and `diff`, or a timestamp less a timestamp, is a duration of the column's unit (a `timedelta` in Python), compared with a `datetime.timedelta` of whole units. The frame forms run on sorted frames only: a frame that is not sorted has no row order, and `shift` and `diff` refuse it by name.

## Related

- How do I compare each row with the previous row (lag, lead, change)? (rank 77, works; no page yet)
- [How do I compute a running total per group?](../48-compute-running-total-per-group/page.md) (rank 48, works)
- [How do I rank rows within a group?](../49-rank-rows-within-group/page.md) (rank 49, works)
- How do I filter rows by a date range? (rank 83, works)
- How do I add days to a date or take the difference between dates? (rank 79, partial; no page yet)
- [How do I read a Parquet file?](../15-read-parquet-file/page.md) (rank 15, works)
