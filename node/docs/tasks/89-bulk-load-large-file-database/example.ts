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
