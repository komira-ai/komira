# How do I split events into sessions by time gap?

Order each user's events, flag the ones more than 30 minutes after the user's previous event with `date_diff` and `lag`, and number the sessions with a running `sum` of the flag.

<!-- include example.sql -->
```sql
-- The input file: events as (user, time), out of order, written by COPY to
-- Parquet so that ts is a timestamp column. make_timestamp(y, m, d, h, mi,
-- s) makes a timestamp from its parts.
COPY (
  SELECT 1 AS user_id, make_timestamp(2026, 9, 1, 10, 30, 0) AS ts
  UNION ALL SELECT 1, make_timestamp(2026, 9, 1, 9, 0, 0)
  UNION ALL SELECT 1, make_timestamp(2026, 9, 1, 9, 25, 0)
  UNION ALL SELECT 1, make_timestamp(2026, 9, 1, 9, 10, 0)
  UNION ALL SELECT 1, make_timestamp(2026, 9, 1, 10, 31, 0)
  UNION ALL SELECT 2, make_timestamp(2026, 9, 1, 12, 0, 0)
  UNION ALL SELECT 2, make_timestamp(2026, 9, 1, 12, 30, 0)
  UNION ALL SELECT 2, make_timestamp(2026, 9, 1, 13, 0, 1)
  UNION ALL SELECT 3, make_timestamp(2026, 9, 2, 8, 0, 0)
) TO 'events.parquet' (FORMAT parquet);

-- A new session starts when the gap to the user's previous event is over
-- 30 minutes (1800 seconds). One CTE per step: seconds since a fixed start,
-- the previous event's seconds, a 1/0 flag for "starts a session", and the
-- running sum of the flag, which numbers the sessions. The query prints
-- the time of day of each event.
WITH a AS (
  SELECT user_id, ts, date_diff('second', TIMESTAMP '2026-09-01 00:00:00', ts) AS secs
  FROM read_parquet('events.parquet')
), b AS (
  SELECT user_id, ts, secs,
    lag(secs) OVER (PARTITION BY user_id ORDER BY secs) AS prev_secs
  FROM a
), c AS (
  SELECT user_id, ts, secs,
    CASE WHEN prev_secs IS NULL OR secs - prev_secs > 1800 THEN 1 ELSE 0 END AS is_new
  FROM b
)
SELECT user_id, day(ts) AS day, hour(ts) AS hour, minute(ts) AS minute, second(ts) AS second,
  sum(is_new) OVER (PARTITION BY user_id ORDER BY secs
    ROWS BETWEEN UNBOUNDED PRECEDING AND CURRENT ROW) AS session_no
FROM c
ORDER BY user_id, secs;
```

Output:

<!-- include expected_output.txt -->
```text
Count
9
user_id	day	hour	minute	second	session_no
1	1	9	0	0	1
1	1	9	10	0	1
1	1	9	25	0	1
1	1	10	30	0	2
1	1	10	31	0	2
2	1	12	0	0	1
2	1	12	30	0	1
2	1	13	0	1	2
3	2	8	0	0	1
```

To run the statements:

1. Save them as `example.sql` in an empty folder.
2. Python: run `pip install komira`, save the lines below as `run_sql.py` in that folder, and run `python run_sql.py` there.
3. TypeScript, on Node.js 22.18 or later: in that folder run `npm init -y`, then `npm pkg set type=module` (the lines use top-level `await`, which needs an ES module), then `npm install @komira-ai/komira apache-arrow`; save the lines below as `run_sql.ts`, and run `node run_sql.ts` there.

<!-- include run_sql.py -->
```python
import komira

with komira.Session() as s:
    for statement in filter(str.strip, open("example.sql").read().split(";\n")):
        table = s.sql(statement).to_arrow()
        print("\t".join(table.column_names))
        for row in table.to_pylist():
            print("\t".join("NULL" if v is None else str(v) for v in row.values()))
```

<!-- include run_sql.ts -->
```typescript
import { readFileSync } from "node:fs";
import { Session } from "@komira-ai/komira";

const s = new Session();
for (const statement of readFileSync("example.sql", "utf8").split(";\n").filter((q) => q.trim())) {
  const table = await (await s.sql(statement)).toArrow();
  const names = table.schema.fields.map((f) => f.name);
  console.log(names.join("\t"));
  for (const row of table) {
    console.log(names.map((n) => { const v: unknown = row[n]; return v == null ? "NULL" : String(v); }).join("\t"));
  }
}
s.close();
```

## Notes

- The gap is measured in seconds: `date_diff('second', <start>, ts)` counts whole seconds from a fixed start time, so a gap of exactly 1800 seconds stays in the session (user 2, 12:00:00 to 12:30:00) and 1801 seconds starts a new one (user 2, 13:00:01).
- Every step is its own CTE because a window function takes plain columns: `lag` reads `secs`, the `CASE` flag reads `prev_secs`, and the running `sum` reads the flag. `lag` and the windows order by `secs` and not by `ts`, because a window's `ORDER BY` on a timestamp column is refused today.
- `ts - prev > INTERVAL '30 minutes'` is not served: komira has no interval value, only a constant date plus or minus an interval. Compare seconds as above.
- The timestamps must be a timestamp column, as Parquet gives: a CSV file with `YYYY-MM-DD HH:MM:SS` text reads that column as text, which `date_diff` refuses by name. `make_timestamp(y, m, d, h, mi, s)` makes a timestamp from its parts, and `COPY ... TO 'events.parquet' (FORMAT parquet)` keeps its type.
- The first event of each user has no previous event (`lag` is NULL), so it starts session 1, and sessions are numbered per user from 1.
- The example prints the day, hour, minute and second of each event, which are integers, rather than the timestamp itself: the Python lines and the TypeScript lines print a timestamp differently, and no expression turns a date or a timestamp into text yet: `CAST(d AS VARCHAR)` and `strftime` are refused by name.
- Sort the result with `ORDER BY`: rows come back in no promised order otherwise.

## Related

- [How do I read a Parquet file?](../15-read-parquet-file/page.md) (rank 15)
- [How do I compute a running total per group?](../48-compute-running-total-per-group/page.md) (rank 48)
- [How do I rank rows within a group?](../49-rank-rows-within-group/page.md) (rank 49)
- [How do I compare each row with the previous row (lag, lead, change)?](../77-compare-row-previous-row/page.md) (rank 77)
- [How do I add days to a date or take the difference between dates?](../79-add-days-date-take-difference-dates/page.md) (rank 79)
- [How do I filter rows by a date range?](../83-filter-rows-date-range/page.md) (rank 83)
