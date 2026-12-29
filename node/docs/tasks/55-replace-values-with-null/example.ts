import { writeFileSync } from "node:fs";

import { col, len, scanCsv, when, type Result } from "@komira-ai/komira";

// -1 and -99 are placeholders for a missing score, and N/A, n/a and - for a
// missing text.
writeFileSync(
  "contacts.csv",
  "name,city,phone,score\nAna,Oslo,555-0101,8\nBo,N/A,n/a,-1\nCy,Lima,555-0103,6\nDi,N/A,-,-99\n",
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

const contacts = scanCsv("contacts.csv").sort("name");
const score = col("score");

// when(value equals the placeholder).then(null).otherwise(value) is NULL
// where the value equals the placeholder.
await print(await contacts.select(
  "name",
  when(score.eq(-1)).then(null).otherwise(score).alias("score"),
).collect());

// Several placeholders at once: isIn takes the list.
const clean = when(score.isIn([-1, -99])).then(null).otherwise(score);
await print(await contacts.select("name", clean.alias("score")).collect());

// The NULLs are real: count, min and sum skip them, where min over the
// placeholders finds -99.
await print(await contacts.select(
  len().alias("n_rows"),
  clean.count().alias("n_scores"),
  score.min().alias("min_raw"),
  clean.min().alias("min_score"),
  clean.sum().alias("total"),
).collect());
