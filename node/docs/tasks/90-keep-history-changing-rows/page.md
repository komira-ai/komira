# How do I keep history of changing rows (slowly changing dimension)?

Build the history rows in SQL with komira (`lag` finds each change, `lead` gives each version its end day), take them as Arrow, and store them with the database's own driver; Node.js has one for SQLite, `node:sqlite`.

<!-- include example.ts -->
```typescript
import { writeFileSync } from "node:fs";
import { DatabaseSync, type SQLInputValue } from "node:sqlite";

import { Session } from "@komira-ai/komira";

// A log of daily snapshots: the tier each customer was on, as the day's
// export saw it (days are YYYYMMDD integers). A customer who has not changed
// tier appears again with the same tier.
writeFileSync(
  "snapshots.csv",
  "customer,tier,day_key\n" +
    "1,1,20260901\n" +
    "1,1,20260902\n" +
    "1,2,20260903\n" +
    "1,2,20260904\n" +
    "1,3,20260905\n" +
    "2,1,20260901\n" +
    "2,1,20260903\n" +
    "3,2,20260902\n" +
    "3,1,20260904\n",
);

// Each tier a customer was on becomes one row with the day it began and the
// day the next one began (NULL while it is the current one). lag() finds the
// days the tier changed; the WHERE keeps only those, and lead() then reads
// the start of the next kept row.
const HISTORY = `
SELECT customer, tier, day_key AS valid_from,
       lead(day_key) OVER (PARTITION BY customer ORDER BY day_key) AS valid_to
FROM (
    SELECT customer, tier, day_key,
           lag(tier) OVER (PARTITION BY customer ORDER BY day_key) AS prev_tier
    FROM read_csv('snapshots.csv')
) AS s
WHERE prev_tier IS NULL OR prev_tier <> tier
ORDER BY customer, valid_from
`;

// A value of an Arrow row as SQLite binds it: an integer column gives a
// bigint, and a missing value null.
function sqlValue(v: unknown): SQLInputValue {
  return v == null ? null : typeof v === "bigint" || typeof v === "number" ? v : String(v);
}

// Prints what a SQLite query returns: a line of its column names, then a line
// per row, the values separated by a tab.
function show(db: DatabaseSync, sql: string, ...params: SQLInputValue[]): void {
  const rows = db.prepare(sql).all(...params);
  console.log(Object.keys(rows[0] ?? {}).join("\t"));
  for (const row of rows) {
    console.log(Object.values(row).map((v) => (v === null ? "NULL" : String(v))).join("\t"));
  }
}

const s = new Session();
const history = await (await s.sql(HISTORY)).toArrow();
s.close();

// komira hands back Arrow; node:sqlite stores the history table.
const db = new DatabaseSync("history.db");
db.exec("CREATE TABLE tier_history (customer INTEGER, tier INTEGER, valid_from INTEGER, valid_to INTEGER)");
const insert = db.prepare("INSERT INTO tier_history VALUES (?, ?, ?, ?)");
db.exec("BEGIN");
for (const row of history) {
  insert.run(sqlValue(row["customer"]), sqlValue(row["tier"]), sqlValue(row["valid_from"]), sqlValue(row["valid_to"]));
}
db.exec("COMMIT");

show(db, "SELECT * FROM tier_history ORDER BY customer, valid_from");
console.log("current:");
show(db, "SELECT customer, tier FROM tier_history WHERE valid_to IS NULL ORDER BY customer");
const asOf = 20260903;
console.log("as of", asOf);
show(
  db,
  "SELECT customer, tier FROM tier_history WHERE valid_from <= ? AND (valid_to IS NULL OR ? < valid_to) ORDER BY customer",
  asOf,
  asOf,
);
db.close();
```

Output:

<!-- include expected_output.txt -->
```text
customer	tier	valid_from	valid_to
1	1	20260901	20260903
1	2	20260903	20260905
1	3	20260905	NULL
2	1	20260901	NULL
3	2	20260902	20260904
3	1	20260904	NULL
current:
customer	tier
1	3
2	1
3	1
as of 20260903
customer	tier
1	2
2	1
3	2
```

## Notes

- It needs Node.js 22.18 or later, which runs a `.ts` file as it is written (`node example.ts`), and the package `@komira-ai/komira` with its peer `apache-arrow`. `node:sqlite` comes with Node.js and needs no install and no flag there.
- This is the type 2 form of a slowly changing dimension: one row per version of a customer, with the day it began (`valid_from`) and the day the next version began (`valid_to`, NULL for the current one). A point-in-time question is then a range test on those two columns, as the last lines of the output show.
- komira computes the versions from the whole snapshot log each run. `lag(tier)` is NULL on a customer's first snapshot and differs from `tier` where the tier changed; the `WHERE` keeps those rows only, and `lead(day_key)` over the kept rows is the start of the next version. The window functions are those of rank 77.
- The CSV file is read in the query, with `read_csv('snapshots.csv')`, where the Python example registers it with `register_csv`: the package's `registerCsv` rejects with `UnsupportedOperation` today.
- komira cannot read the history table back from the database (komira-ai/komira#2334) or change it (komira-ai/komira#2335), so the history is rebuilt from the log rather than extended in place by closing the current row and adding a new one. The driver stores the result.
- komira cannot yet write the rows itself: `probe_native_update.ts` beside this page tries `UPDATE` through komira and must fail with the line in `probe_native_update.error.txt`. The day it runs to the end, this page's check goes red, and the page and the catalogue status change with it.
- The days are integers of the form YYYYMMDD, which sort and compare as days do. A DATE column cannot be the argument of `lag` or `lead` yet (the lowering refuses it with `LOWERING_WINDOW_UNSERVED`; integer, float and text columns are served), which is why the days are integers.
- `toArrow()` gives an `apache-arrow` `Table`. An integer column is a 64-bit integer, which a row gives as a `bigint`; `node:sqlite` binds a `bigint` as an INTEGER and reads an INTEGER back as a `number`.

## Related

- [How do I compare each row with the previous row (lag, lead, change)?](../77-compare-row-previous-row/page.md) (rank 77)
- [How do I read a JSON file and write the records to a database?](../22-read-json-file-write-records-database/page.md) (rank 22)
- [How do I compare two datasets and show the differences?](../70-compare-two-datasets-show-differences/page.md) (rank 70)
- How do I upsert rows into a database table? (rank 85)
- How do I append rows to an existing database table? (rank 88)
