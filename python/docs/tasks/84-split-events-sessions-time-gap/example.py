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

# pandas-shaped, in seconds: seconds since a fixed start (a timestamp less a
# datetime is a duration), sorted by user and time; a row starts a session
# when it is a user's first or comes over 1800 seconds after the one before,
# and the running sum of that flag per user numbers the sessions. Checked
# against the sessions Python finds in the events list.
with komira.Session() as s:
    df = komira.read_parquet("events.parquet", session=s)
    df["secs"] = (df["ts"] - dt.datetime(2026, 9, 1)).dt.total_seconds()
    by = df.sort_values(["user_id", "secs"])
    by["gap"] = by["secs"].diff()
    by["user_step"] = by["user_id"].diff()
    first = by["user_step"].isna() | (by["user_step"] != 0)
    by["is_new"] = (first | (by["gap"] > 1800)).astype("int64")
    by["session_no"] = by.groupby("user_id")["is_new"].cumsum()
    frame = by[["user_id", "ts", "session_no"]].materialize().to_arrow().to_pylist()

expected = []
for user in sorted({u for u, _ in events}):
    times = sorted(t for u, t in events if u == user)
    number = 0
    for i, t in enumerate(times):
        if i == 0 or (t - times[i - 1]).total_seconds() > 1800:
            number += 1
        expected.append({"user_id": user, "ts": t, "session_no": number})
assert frame == expected
