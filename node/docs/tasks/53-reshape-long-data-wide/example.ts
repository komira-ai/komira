import { writeFileSync } from "node:fs";

import { col, lit, scanCsv, when, type Result } from "@komira-ai/komira";

// One row per name and quarter. Bo has no q2 and Cy no q3, and Cy has two q2
// rows.
writeFileSync(
  "scores.csv",
  "name,quarter,score\nAna,q1,10\nAna,q2,20\nAna,q3,30\nBo,q1,5\nBo,q3,7\nCy,q1,1\nCy,q2,2\nCy,q2,4\n",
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

const scores = scanCsv("scores.csv");

// One aggregate over when/then/otherwise per new column, grouped by the row
// key: a name with no row for a quarter gets NULL, and max keeps the larger of
// Cy's two q2 scores.
const quarter = (q: string, name: string = q) =>
  when(col("quarter").eq(lit(q))).then(col("score")).otherwise(null).max().alias(name);
await print(await scores.groupBy("name").agg(quarter("q1"), quarter("q2"), quarter("q3")).sort("name").collect());

// sum adds Cy's two q2 scores. A sum over no value is 0 in the frame, where
// SQL's is NULL, so a quarter with no score reads NULL by its count: q4,
// listed but in no row, is a column of NULLs.
const total = (q: string) => {
  const score = when(col("quarter").eq(lit(q))).then(col("score")).otherwise(null);
  return when(score.count().gt(0)).then(score.sum()).otherwise(null).alias(q);
};
await print(
  await scores.groupBy("name").agg(total("q1"), total("q2"), total("q3"), total("q4")).sort("name").collect(),
);

// The same table by joins: one frame per quarter, each holding the name and
// that quarter's score, left joined onto the names.
let wide = scores.select("name").unique();
for (const q of ["q1", "q2", "q3"]) {
  const part = scores.filter(col("quarter").eq(lit(q))).groupBy("name").agg(col("score").max().alias(q));
  wide = wide.join(part, { on: "name", how: "left" });
}
await print(await wide.sort("name").collect());
