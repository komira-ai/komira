import { writeFileSync } from "node:fs";

import { col, len, scanCsv, type Result } from "@komira-ai/komira";

// Rows 1 and 2 are each written twice.
writeFileSync(
  "people.csv",
  "id,name,city\n1,Ana,Oslo\n2,Bo,Rome\n1,Ana,Oslo\n3,Cy,Oslo\n2,Bo,Rome\n4,Ana,Lima\n",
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

const people = scanCsv("people.csv");

// unique() drops the rows that are equal on every column.
await print(await people.unique().sort("id").collect());

// One row per name: rank the rows of each name by id, highest first, and keep
// rank 1, so the row with the highest id of each name is kept.
await print(
  await people
    .filter(col("id").rank("ordinal", true).over("name").eq(1))
    .sort("name")
    .collect(),
);

// Or rank the rows of each name by id, lowest first: the row with the lowest
// id of each name is kept.
await print(
  await people
    .filter(col("id").rank("ordinal").over("name").eq(1))
    .sort("id")
    .collect(),
);

// Keep only the rows that no other row equals: unique with keep "none" drops
// every row that has a copy.
await print(await people.unique({ keep: "none" }).sort("id").collect());

// How many rows are left once the copies are dropped.
await print(await people.unique().select(len().alias("rows_kept")).collect());

// Only the names: select the column first.
await print(await people.select("name").unique().sort("name").collect());
