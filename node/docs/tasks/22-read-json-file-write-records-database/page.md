# How do I read a JSON file and write the records to a database?

Read the JSON Lines file in the query with `read_json`, take the answer as Arrow, and write its rows with the database's own driver: Node.js has one for SQLite, `node:sqlite`. komira does not write to a database itself yet.

<!-- include example.ts -->
```typescript
import { writeFileSync } from "node:fs";
import { DatabaseSync, type SQLInputValue } from "node:sqlite";

import { Session, type Result } from "@komira-ai/komira";

// A JSON Lines file: one object per line. A key a record lacks reads as NULL.
const events = [
  { id: 1, name: "ana", kind: "click", ms: 120 },
  { id: 2, name: "bo", kind: "view", ms: 40 },
  { id: 3, name: "ana", kind: "view", ms: 75 },
  { id: 4, name: "cy", kind: "click" },
];
writeFileSync("events.jsonl", events.map((e) => JSON.stringify(e) + "\n").join(""));

// A value of an Arrow row as SQLite binds it: an integer column gives a
// bigint, a text column a string, and a missing value null.
function sqlValue(v: unknown): SQLInputValue {
  return v == null ? null : typeof v === "bigint" || typeof v === "number" ? v : String(v);
}

// Writes every row of a komira result into the SQLite table `table`, the
// values in the order of the result's columns, in one transaction.
async function insertAll(db: DatabaseSync, table: string, result: Result): Promise<number> {
  const rows = await result.toArrow();
  const names = rows.schema.fields.map((f) => f.name);
  const insert = db.prepare(`INSERT INTO ${table} VALUES (${names.map(() => "?").join(", ")})`);
  db.exec("BEGIN");
  for (const row of rows) {
    insert.run(...names.map((n) => sqlValue(row[n])));
  }
  db.exec("COMMIT");
  return rows.numRows;
}

// Prints what a SQLite query returns: a line of its column names, then a line
// per row, the values separated by a tab.
function show(db: DatabaseSync, sql: string): void {
  const rows = db.prepare(sql).all();
  console.log(Object.keys(rows[0] ?? {}).join("\t"));
  for (const row of rows) {
    console.log(Object.values(row).map((v) => (v === null ? "NULL" : String(v))).join("\t"));
  }
}

// komira hands back Arrow; Node.js's own SQLite module, node:sqlite, writes it.
const db = new DatabaseSync("events.db");
db.exec("CREATE TABLE events (id INTEGER PRIMARY KEY, name TEXT, kind TEXT, ms INTEGER)");
db.exec("CREATE TABLE per_name (name TEXT PRIMARY KEY, events INTEGER, slowest INTEGER)");

const s = new Session();
const written = await insertAll(db, "events", await s.sql(
  "SELECT id, name, kind, ms FROM read_json('events.jsonl') ORDER BY id",
));
const perName = await insertAll(db, "per_name", await s.sql(
  "SELECT name, count(*) AS events, max(ms) AS slowest FROM read_json('events.jsonl') GROUP BY name ORDER BY name",
));
s.close();
console.log(written, perName);

show(db, "SELECT * FROM events ORDER BY id");
show(db, "SELECT * FROM per_name ORDER BY name");
db.close();
```

Output:

<!-- include expected_output.txt -->
```text
4 3
id	name	kind	ms
1	ana	click	120
2	bo	view	40
3	ana	view	75
4	cy	click	NULL
name	events	slowest
ana	2	120
bo	1	40
cy	1	NULL
```

## Notes

- It needs Node.js 22.18 or later, which runs a `.ts` file as it is written (`node example.ts`), and the package `@komira-ai/komira` with its peer `apache-arrow`. `node:sqlite` comes with Node.js and needs no install and no flag there.
- The JSON Lines file is read in the query, with `read_json('events.jsonl')`, where the Python example registers it with `register_json`: the package's `registerNdjson` rejects with `UnsupportedOperation` today.
- komira hands back Arrow and the database's own driver writes it: `insertAll` prepares one `INSERT` with a `?` per column of the result and runs it once per row, between `BEGIN` and `COMMIT`, so the rows land as one transaction. A value missing from a record is NULL in the table.
- komira reads newline-delimited JSON (one object per line) with flat values today. A file that is one array of records, or records with nested objects, is not read yet: komira-ai/komira#2338.
- komira has no database connector yet, so the write goes through the driver: komira-ai/komira#2335 tracks writing to a database table from komira itself. `probe_native_insert.ts` beside this page tries `INSERT INTO ... SELECT` through komira and must fail with the line in `probe_native_insert.error.txt`. The day it runs to the end, this page's check goes red, and the page and the catalogue status change with it.
- `toArrow()` gives an `apache-arrow` `Table`. An integer column is a 64-bit integer, which a row gives as a `bigint`; `node:sqlite` binds a `bigint` as an INTEGER and reads an INTEGER back as a `number`.
- Rows come back in no promised order unless the query sorts them, so every query that returns more than one row ends in `ORDER BY`.

## Related

- [How do I read a JSON file into a table?](../14-read-json-file-table/page.md) (rank 14)
- [How do I bulk-load a large file into a database?](../89-bulk-load-large-file-database/page.md) (rank 89)
- [How do I keep history of changing rows (slowly changing dimension)?](../90-keep-history-changing-rows/page.md) (rank 90)
- How do I append rows to an existing database table? (rank 88)
