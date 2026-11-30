import { writeFileSync } from "node:fs";

import { Session, type Result } from "@komira-ai/komira";

// A JSON Lines file: one flat object per line. A key a record lacks reads as NULL.
writeFileSync(
  "people.jsonl",
  '{"id": 1, "name": "ana", "score": 9}\n{"id": 2, "name": "bo", "score": 7}\n{"id": 3, "name": "cy"}\n',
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

const s = new Session();

// read_json reads the file as a table in the query itself: the column names
// and types come from the file.
await print(await s.sql("SELECT id, name, score FROM read_json('people.jsonl') ORDER BY id"));

// A table from a file is queried like any other.
await print(await s.sql(
  "SELECT count(*) AS n, count(score) AS scored, max(score) AS best FROM read_json('people.jsonl')",
));

// A bare file name in FROM reads the same file.
await print(await s.sql("SELECT name FROM 'people.jsonl' WHERE score IS NULL"));

s.close();
