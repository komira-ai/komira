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
