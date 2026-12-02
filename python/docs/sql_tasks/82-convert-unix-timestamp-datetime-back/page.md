# How do I convert a Unix timestamp to a datetime and back?

`make_timestamp(unix_s * 1000000)` or `make_timestamp_ms(unix_ms)` makes a timestamp, and `date_diff('second', origin, ts)` against a column holding `make_timestamp(0)` gives the Unix seconds back.

<!-- include example.sql -->
```sql
-- The input file, made by COPY over a query of literal rows: the same
-- three instants as Unix seconds and as Unix milliseconds.
COPY (
  SELECT 1788220800 AS unix_s, 1788220800123 AS unix_ms
  UNION ALL SELECT 1788224461, 1788224461500
  UNION ALL SELECT 1788438896, 1788438896007
) TO 'events.csv' (FORMAT csv, HEADER true);

-- Seconds to TIMESTAMP: make_timestamp counts microseconds since the Unix
-- epoch. The outer query prints the timestamp's parts.
SELECT unix_s, year(ts) AS year, month(ts) AS month, day(ts) AS day,
  hour(ts) AS hour, minute(ts) AS minute, second(ts) AS second
FROM (SELECT unix_s, make_timestamp(unix_s * 1000000) AS ts FROM read_csv('events.csv'))
ORDER BY unix_s;

-- Milliseconds to TIMESTAMP: make_timestamp_ms counts milliseconds.
-- millisecond(ts) is the seconds and the milliseconds of the minute, in
-- milliseconds.
SELECT unix_ms, hour(ts) AS hour, minute(ts) AS minute, millisecond(ts) AS millisecond
FROM (SELECT unix_ms, make_timestamp_ms(unix_ms) AS ts FROM read_csv('events.csv'))
ORDER BY unix_ms;

-- Back: the units from the Unix epoch, make_timestamp(0) kept in a
-- column, to the timestamp.
SELECT unix_s, date_diff('second', origin, ts) AS back_s,
  unix_ms, date_diff('millisecond', origin, ts_ms) AS back_ms
FROM (
  SELECT unix_s, unix_ms, make_timestamp(0) AS origin,
    make_timestamp(unix_s * 1000000) AS ts, make_timestamp_ms(unix_ms) AS ts_ms
  FROM read_csv('events.csv')
)
ORDER BY unix_s;
```

Output:

<!-- include expected_output.txt -->
```text
Count
3
unix_s	year	month	day	hour	minute	second
1788220800	2026	9	1	0	0	0
1788224461	2026	9	1	1	1	1
1788438896	2026	9	3	12	34	56
unix_ms	hour	minute	millisecond
1788220800123	0	0	123
1788224461500	1	1	1500
1788438896007	12	34	56007
unix_s	back_s	unix_ms	back_ms
1788220800	1788220800	1788220800123	1788220800123
1788224461	1788224461	1788224461500	1788224461500
1788438896	1788438896	1788438896007	1788438896007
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

- This form is partial: it makes a timestamp from Unix seconds or milliseconds and takes the Unix time back with `date_diff`, but the direct spellings of the way back are not served yet. `EXTRACT(epoch FROM ts)`, `date_part('epoch', ts)`, `epoch(ts)` and `epoch_ms(ts)` are refused by name, and so is `to_timestamp(n)` (komira-ai/komira#2344). `probe_epoch.sql` beside this page tries `EXTRACT(epoch FROM ts)` and must fail with the line in `probe_epoch.error.txt`. The day it runs, this page's check goes red, and the page and the catalogue status change with it.
- `make_timestamp(n)` reads `n` as microseconds since the Unix epoch and `make_timestamp_ms(n)` reads milliseconds; both answer a TIMESTAMP with no time zone, the UTC wall-clock time. The argument must be an integer: a DOUBLE is refused by name, so cast it to BIGINT first. A multiplication that does not fit in 64 bits raises an overflow error; it does not wrap.
- `date_diff(unit, a, b)` takes two TIMESTAMP columns (or literals), so the Unix epoch, `make_timestamp(0)`, is named in a subquery and read from the outer query: a call written directly as an argument is refused. It counts whole units, so `'second'` drops the milliseconds.
- The example prints the timestamp's parts, which are integers, rather than the timestamp itself: the Python lines and the TypeScript lines print a timestamp differently, and no expression turns a date or a timestamp into text yet: `CAST(d AS VARCHAR)` and `strftime` are refused by name.
- `millisecond(ts)` is the seconds and the milliseconds of the minute, in milliseconds, as in DuckDB: 12:34:56.007 gives 56007.
- Rows come back in no promised order unless the query sorts them, so every query that returns more than one row ends in `ORDER BY`.

## Related

- [How do I parse strings into dates?](../23-parse-strings-dates/page.md) (rank 23)
- [How do I add days to a date or take the difference between dates?](../79-add-days-date-take-difference-dates/page.md) (rank 79)
- [How do I filter rows by a date range?](../83-filter-rows-date-range/page.md) (rank 83)
- [How do I split events into sessions by time gap?](../84-split-events-sessions-time-gap/page.md) (rank 84)
