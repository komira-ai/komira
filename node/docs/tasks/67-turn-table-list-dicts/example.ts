import { writeFileSync } from "node:fs";

import { col, scanCsv } from "@komira-ai/komira";

writeFileSync("people.csv", "id,name,city\n1,Ana,Oslo\n2,Bo,Lima\n3,Cy,Oslo\n");

// JSON.stringify refuses a bigint, which is how a row gives a 64-bit integer:
// this writes it as a number.
function json(value: unknown): string {
  return JSON.stringify(value, (_key, v: unknown) => (typeof v === "bigint" ? Number(v) : v));
}

const people = scanCsv("people.csv");

// collect() runs the frame, and the answer is read into an apache-arrow
// Table; toArray() gives its rows, and toJSON() makes each row a plain object
// keyed by column name.
const table = await (await people.select("id", "name").sort("id").collect()).toArrow();
const rows = table.toArray().map((row) => row.toJSON());
console.log(json(rows));
console.log(rows.length, typeof rows[0].id, typeof rows[0].name);

// The other shape: one array per column.
const columns = Object.fromEntries(table.schema.fields.map((f) => [f.name, [...(table.getChild(f.name) ?? [])]]));
console.log(json(columns));

// Every column of the file, in its order.
const all = await (await people.sort("id").collect()).toArrow();
console.log(json(all.toArray().map((row) => row.toJSON())));

// An answer with no row is an empty array.
const none = await (await people.filter(col("id").gt(10)).select("id", "name").collect()).toArrow();
console.log(json(none.toArray().map((row) => row.toJSON())));
