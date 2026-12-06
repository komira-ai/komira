// A task example that writes SQLite: it opens an in-memory database through
// node:sqlite, inserts two rows and prints them.
import { DatabaseSync } from "node:sqlite";

const db = new DatabaseSync(":memory:");
db.exec("CREATE TABLE people (id INTEGER, name TEXT)");
const insert = db.prepare("INSERT INTO people VALUES (?, ?)");
insert.run(1, "Ana");
insert.run(2, "Bo");
const rows = db.prepare("SELECT id, name FROM people ORDER BY id").all();
console.log(JSON.stringify(rows));
db.close();
