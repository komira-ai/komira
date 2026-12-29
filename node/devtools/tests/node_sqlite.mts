// Opens an in-memory SQLite database through node:sqlite: it type-checks only
// if the pinned @types/node declares the module.
import { DatabaseSync } from "node:sqlite";

const db = new DatabaseSync(":memory:");
db.exec("CREATE TABLE people (id INTEGER, name TEXT)");
const insert = db.prepare("INSERT INTO people VALUES (?, ?)");
insert.run(1, "Ana");
insert.run(2, "Bo");
const rows = db.prepare("SELECT id, name FROM people ORDER BY id").all();
console.log(JSON.stringify(rows));
db.close();
