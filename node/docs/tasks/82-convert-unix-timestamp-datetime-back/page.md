# How do I convert a Unix timestamp to a datetime and back?

`make_timestamp(unix_s * 1000000)` or `make_timestamp_ms(unix_ms)` in the query makes a timestamp, which a row gives as its Unix milliseconds; `date_diff` against `make_timestamp(0)` in the query, or that number itself, gives the Unix time back.

<!-- include example.ts -->
```typescript
import { writeFileSync } from "node:fs";

import { Session, type Result } from "@komira-ai/komira";

// The same three instants as Unix seconds and as Unix milliseconds.
writeFileSync(
  "events.csv",
  "unix_s,unix_ms\n" +
    "1788220800,1788220800123\n" +
    "1788224461,1788224461500\n" +
    "1788438896,1788438896007\n",
);

// Prints a result: a line of its column names, then a line per row, the
// values separated by a tab.
async function print(result: Result): Promise<void> {
  const table = await result.toArrow();
  const names = table.schema.fields.map((f) => f.name);
  console.log(names.join("\t"));
  for (const row of table) {
    console.log(names.map((n) => { const v: unknown = row[n]; return v == null ? "NULL" : String(v); }).join("\t"));
  }
}

// A row gives a timestamp as its milliseconds since the Unix epoch, which
// a Date holds as they are; toISOString writes it in UTC.
function iso(v: unknown): string {
  return new Date(Number(v)).toISOString();
}

const s = new Session();

// To a timestamp: make_timestamp counts microseconds since the Unix epoch,
// make_timestamp_ms milliseconds.
const rows = await (await s.sql(
  "SELECT unix_s, make_timestamp(unix_s * 1000000) AS ts," +
    " unix_ms, make_timestamp_ms(unix_ms) AS ts_ms" +
    " FROM read_csv('events.csv') ORDER BY unix_s",
)).toArrow();
console.log("unix_s\tts\tunix_ms\tts_ms");
for (const row of rows) {
  console.log([String(row["unix_s"]), iso(row["ts"]), String(row["unix_ms"]), iso(row["ts_ms"])].join("\t"));
}

// Back, in the query: the units from the Unix epoch, make_timestamp(0) kept
// in a column, to the timestamp.
await print(await s.sql(
  "SELECT unix_s, date_diff('second', origin, ts) AS back_s," +
    " unix_ms, date_diff('millisecond', origin, ts_ms) AS back_ms" +
    " FROM (SELECT unix_s, unix_ms, make_timestamp(0) AS origin," +
    " make_timestamp(unix_s * 1000000) AS ts, make_timestamp_ms(unix_ms) AS ts_ms" +
    " FROM read_csv('events.csv')) AS e ORDER BY unix_s",
));

// Back, in TypeScript: the number a row gives is the Unix milliseconds,
// and the whole seconds are its thousandths, rounded down.
console.log("ts_ms\tunix_s");
for (const row of rows) {
  const ms = Number(row["ts_ms"]);
  console.log(`${String(ms)}\t${String(Math.floor(ms / 1000))}`);
}

s.close();
```

Output:

<!-- include expected_output.txt -->
```text
unix_s	ts	unix_ms	ts_ms
1788220800	2026-09-01T00:00:00.000Z	1788220800123	2026-09-01T00:00:00.123Z
1788224461	2026-09-01T01:01:01.000Z	1788224461500	2026-09-01T01:01:01.500Z
1788438896	2026-09-03T12:34:56.000Z	1788438896007	2026-09-03T12:34:56.007Z
unix_s	back_s	unix_ms	back_ms
1788220800	1788220800	1788220800123	1788220800123
1788224461	1788224461	1788224461500	1788224461500
1788438896	1788438896	1788438896007	1788438896007
ts_ms	unix_s
1788220800123	1788220800
1788224461500	1788224461
1788438896007	1788438896
```

## Notes

- It needs Node.js 22.18 or later, which runs a `.ts` file as it is written (`node example.ts`), and the package `@komira-ai/komira` with its peer `apache-arrow`.
- This form is partial, as the SQL one is: it makes a timestamp from Unix seconds or milliseconds and takes the Unix time back with `date_diff`, but the direct spellings of the way back are not served yet. `EXTRACT(epoch FROM ts)`, `date_part('epoch', ts)`, `epoch(ts)` and `epoch_ms(ts)` are refused by name, and so is `to_timestamp(n)` (komira-ai/komira#2344). `probe_epoch.ts` beside this page tries `EXTRACT(epoch FROM ts)` and must fail with the line in `probe_epoch.error.txt`. The day it runs, this page's check goes red, and the page and the catalogue status change with it.
- The CSV file is read in the query, with `read_csv('events.csv')`, where the Python example registers it with `register_csv`: the package's `registerCsv` checks its arguments and then rejects with `UnsupportedOperation` today.
- `make_timestamp(n)` reads `n` as microseconds since the Unix epoch and `make_timestamp_ms(n)` reads milliseconds; both answer a TIMESTAMP with no time zone, the UTC wall-clock time. The argument must be an integer: a DOUBLE is refused by name, so cast it to BIGINT first. A multiplication that does not fit in 64 bits raises an overflow error; it does not wrap.
- `date_diff(unit, a, b)` takes two TIMESTAMP columns (or literals), so the Unix epoch, `make_timestamp(0)`, is named in a subquery and read from the outer query: a call written directly as an argument is refused. It counts whole units, so `'second'` drops the milliseconds.
- `apache-arrow` gives a timestamp as a `number`, its milliseconds since the Unix epoch; the microseconds below a millisecond are cut off. A `Date` holds that number as it is, and `toISOString` writes it in UTC with its milliseconds.
- The way back in TypeScript is the number itself: it is the Unix milliseconds, `getTime()` of the `Date` gives it again, and `Math.floor(ms / 1000)` is the whole seconds.
- `date_diff` answers a 64-bit integer, which a row gives as a `bigint`; `String` writes it without the `n`.
- Rows come back in no promised order unless the query sorts them, so both queries end in `ORDER BY`.

## Related

- [How do I parse strings into dates?](../23-parse-strings-dates/page.md) (rank 23)
- [How do I add days to a date or take the difference between dates?](../79-add-days-date-take-difference-dates/page.md) (rank 79)
- [How do I filter rows by a date range?](../83-filter-rows-date-range/page.md) (rank 83)
- [How do I split events into sessions by time gap?](../84-split-events-sessions-time-gap/page.md) (rank 84)
