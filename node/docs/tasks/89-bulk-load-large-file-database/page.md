# How do I bulk-load a large file into a database?

Let komira read and filter the file, take the answer batch by batch with `for await`, and insert each batch with one prepared statement inside one transaction of the database's own driver, here Node.js's `node:sqlite`. komira does not load the database itself yet.

<!-- include example.ts -->
```typescript
import { writeFileSync } from "node:fs";
import { DatabaseSync, type SQLInputValue } from "node:sqlite";

import { Session } from "@komira-ai/komira";

// A CSV file of 12,000 sales, standing in for a file too big to hold as
// JavaScript objects. A cents of 0 marks a test row that must not be loaded.
const regions = ["north", "south", "east", "west"];
let text = "id,region,cents\n";
for (let i = 1; i <= 12000; i++) {
  text += `${i},${regions[i % 4]},${(i * 37) % 1000}\n`;
}
writeFileSync("sales.csv", text);

// A value of an Arrow row as SQLite binds it: an integer column gives a
// bigint, a text column a string, and a missing value null.
function sqlValue(v: unknown): SQLInputValue {
  return v == null ? null : typeof v === "bigint" || typeof v === "number" ? v : String(v);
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

const db = new DatabaseSync("sales.db");
db.exec("CREATE TABLE sales (id INTEGER PRIMARY KEY, region TEXT, cents INTEGER)");
const insert = db.prepare("INSERT INTO sales VALUES (?, ?, ?)");

const s = new Session();
const total = await (await s.sql("SELECT count(*) AS n FROM read_csv('sales.csv')")).toArrow();
console.log("rows in the file:", String(total.get(0)?.["n"]));

// komira reads the file and drops the test rows; the answer arrives as Arrow
// record batches, and each batch is inserted before the next is taken, all in
// one transaction with one prepared INSERT.
const answer = await s.sql("SELECT id, region, cents FROM read_csv('sales.csv') WHERE cents > 0");
db.exec("BEGIN");
for await (const batch of answer) {
  for (const row of batch) {
    insert.run(sqlValue(row["id"]), sqlValue(row["region"]), sqlValue(row["cents"]));
  }
}
db.exec("COMMIT");
s.close();

show(db, "SELECT count(*) AS n, sum(cents) AS cents FROM sales");
show(db, "SELECT region, count(*) AS n, sum(cents) AS cents FROM sales GROUP BY region ORDER BY region");
db.close();
```

Output:

<!-- include expected_output.txt -->
```text
rows in the file: 12000
n	cents
11988	5994000
region	n	cents
east	3000	1500000
north	2988	1494000
south	3000	1497000
west	3000	1503000
```

## Notes

- It needs Node.js 22.18 or later, which runs a `.ts` file as it is written (`node example.ts`), and the package `@komira-ai/komira` with its peer `apache-arrow`. `node:sqlite` comes with Node.js and needs no install and no flag there.
- komira reads and filters the file; the database's driver does the load. `for await` over the result hands over its Arrow record batches one at a time, so the JavaScript side holds the rows of one batch at a time, where `toArrow()` would hold them all. The file here has 12,000 rows to stay small; the shape is the same for a larger one.
- One prepared `INSERT` runs once per row, between one `BEGIN` and one `COMMIT`, so the load is one transaction rather than one per row.
- The CSV file is read in the query, with `read_csv('sales.csv')`, where the Python example registers it with `register_csv`: the package's `registerCsv` rejects with `UnsupportedOperation` today.
- komira has no database connector yet, so the write goes through the driver: komira-ai/komira#2335 tracks writing to a database table from komira itself. `probe_native_attach.ts` beside this page tries `ATTACH` through komira and must fail with the line in `probe_native_attach.error.txt`. The day it runs to the end, this page's check goes red, and the page and the catalogue status change with it.
- `toArrow()` gives an `apache-arrow` `Table`. An integer column is a 64-bit integer, which a row gives as a `bigint`; `node:sqlite` binds a `bigint` as an INTEGER and reads an INTEGER back as a `number`.

## Related

- [How do I process a CSV that does not fit in memory?](../28-process-csv-larger-than-memory/page.md) (rank 28)
- [How do I read a JSON file and write the records to a database?](../22-read-json-file-write-records-database/page.md) (rank 22)
- How do I append rows to an existing database table? (rank 88)
- How do I write a DataFrame to a database table? (rank 21)
