# How do I split events into sessions by time gap?

Order each user's events in the query, flag the ones more than 30 minutes after the user's previous event with `date_diff` and `lag`, and number the sessions with a running `sum` of the flag.

<!-- include example.ts -->
```typescript
import { Session } from "@komira-ai/komira";

const s = new Session();

// Events as (user, time), out of order, written by COPY to a Parquet file so
// that ts is a timestamp column; make_timestamp(y, m, d, h, mi, s) makes a
// timestamp from its parts. registerParquet names the file as a table.
await (await s.sql(
  "COPY (SELECT 1 AS user_id, make_timestamp(2026, 9, 1, 10, 30, 0) AS ts" +
    " UNION ALL SELECT 1, make_timestamp(2026, 9, 1, 9, 0, 0)" +
    " UNION ALL SELECT 1, make_timestamp(2026, 9, 1, 9, 25, 0)" +
    " UNION ALL SELECT 1, make_timestamp(2026, 9, 1, 9, 10, 0)" +
    " UNION ALL SELECT 1, make_timestamp(2026, 9, 1, 10, 31, 0)" +
    " UNION ALL SELECT 2, make_timestamp(2026, 9, 1, 12, 0, 0)" +
    " UNION ALL SELECT 2, make_timestamp(2026, 9, 1, 12, 30, 0)" +
    " UNION ALL SELECT 2, make_timestamp(2026, 9, 1, 13, 0, 1)" +
    " UNION ALL SELECT 3, make_timestamp(2026, 9, 2, 8, 0, 0))" +
    " TO 'events.parquet' (FORMAT parquet)",
)).toArrow();
await s.registerParquet("events", "events.parquet");

// A new session starts when the gap to the user's previous event is over 30
// minutes (1800 seconds). One CTE per step: seconds since a fixed start, the
// previous event's seconds, a 1/0 flag for "starts a session", and the
// running sum of the flag, which numbers the sessions.
const SESSIONS = `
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
ORDER BY user_id, secs
`;

// A row gives a timestamp as its milliseconds since the Unix epoch (UTC):
// toISOString writes it, and its first 19 characters are the date and time.
console.log("user_id\tts\tsession_no");
for (const row of await (await s.sql(SESSIONS)).toArrow()) {
  const ts = new Date(Number(row["ts"])).toISOString().slice(0, 19).replace("T", " ");
  console.log(`${String(row["user_id"])}\t${ts}\t${String(row["session_no"])}`);
}

s.close();
```

Output:

<!-- include expected_output.txt -->
```text
user_id	ts	session_no
1	2026-09-01 09:00:00	1
1	2026-09-01 09:10:00	1
1	2026-09-01 09:25:00	1
1	2026-09-01 10:30:00	2
1	2026-09-01 10:31:00	2
2	2026-09-01 12:00:00	1
2	2026-09-01 12:30:00	1
2	2026-09-01 13:00:01	2
3	2026-09-02 08:00:00	1
```

## Notes

- It needs Node.js 22.18 or later, which runs a `.ts` file as it is written (`node example.ts`), and the package `@komira-ai/komira` with its peer `apache-arrow`.
- The events are written to `events.parquet` by a `COPY` the session runs, and `registerParquet` names the file as the table `events`, as the Python example's `register_parquet` does.
- The gap is measured in seconds: `date_diff('second', <start>, ts)` counts whole seconds from a fixed start time, so a gap of exactly 1800 seconds stays in the session (user 2, 12:00:00 to 12:30:00) and 1801 seconds starts a new one (user 2, 13:00:01).
- Every step is its own CTE because a window function takes plain columns: `lag` reads `secs`, the `CASE` flag reads `prev_secs`, and the running `sum` reads the flag. `lag` and the windows order by `secs` and not by `ts`, because a window's `ORDER BY` on a timestamp column is refused today.
- `ts - prev > INTERVAL '30 minutes'` is not served: komira has no interval value, only a constant date plus or minus an interval. Compare seconds as above.
- The timestamps must be a timestamp column, as Parquet gives: a CSV file with `YYYY-MM-DD HH:MM:SS` text reads that column as text, which `date_diff` refuses by name. `make_timestamp(y, m, d, h, mi, s)` makes a timestamp from its parts, and `COPY ... TO 'events.parquet' (FORMAT parquet)` keeps its type.
- The first event of each user has no previous event (`lag` is NULL), so it starts session 1, and sessions are numbered per user from 1.
- `apache-arrow` gives a timestamp as a `number`, its milliseconds since the Unix epoch. `new Date(v).toISOString()` writes it in UTC, and its first 19 characters are the date and the time.
- `session_no` is a 64-bit integer, which a row gives as a `bigint`; `String` writes it without the `n`.
- Sort the result with `ORDER BY`: rows come back in no promised order otherwise.

## Related

- [How do I read a Parquet file?](../15-read-parquet-file/page.md) (rank 15)
- [How do I compute a running total per group?](../48-compute-running-total-per-group/page.md) (rank 48)
- [How do I rank rows within a group?](../49-rank-rows-within-group/page.md) (rank 49)
- [How do I compare each row with the previous row (lag, lead, change)?](../77-compare-row-previous-row/page.md) (rank 77)
- [How do I add days to a date or take the difference between dates?](../79-add-days-date-take-difference-dates/page.md) (rank 79)
- [How do I filter rows by a date range?](../83-filter-rows-date-range/page.md) (rank 83)
