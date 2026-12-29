import { writeFileSync } from "node:fs";

import { col, len, scanNdjson, type Result } from "@komira-ai/komira";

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

// scanNdjson reads the file as a frame: the column names and types come from
// the file, and nothing is read until collect().
const people = scanNdjson("people.jsonl");
await print(await people.select("id", "name", "score").sort("id").collect());

// A frame from a file is queried like any other: len() counts the rows,
// count() the values that are not NULL.
await print(
  await people
    .select(len().alias("n"), col("score").count().alias("scored"), col("score").max().alias("best"))
    .collect(),
);

// filter keeps the rows whose score is NULL.
await print(await people.filter(col("score").isNull()).select("name").collect());
