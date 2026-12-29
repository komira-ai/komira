import { writeFileSync } from "node:fs";

import { col, concat, lit, scanCsv, when, type Result } from "@komira-ai/komira";

// One row per name, one column per quarter. Bo has no q2 score: the field is
// empty, which scanCsv reads as NULL.
writeFileSync("scores.csv", "name,q1,q2,q3\nAna,10,20,30\nBo,5,,7\nCy,1,2,3\n");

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

// unpivot: one row per name and listed column. The column's name goes into
// quarter and its value into score. dropNulls leaves out the rows with a
// NULL score.
const long = scores.unpivot("name", ["q1", "q2", "q3"], { variableName: "quarter", valueName: "score" });
await print(await long.dropNulls("score").sort(["name", "quarter"]).collect());

// Without dropNulls, Bo's missing q2 is kept as a row with a NULL score.
await print(await long.sort(["name", "quarter"]).collect());

// A column not listed (q3) stays a column, repeated on each of its name's
// rows. A when/then/otherwise gives a column's rows a label of their own.
const label = when(col("quarter").eq(lit("q1"))).then(lit("first")).otherwise(lit("second")).alias("quarter");
const some = scores.unpivot(["name", "q3"], ["q1", "q2"], { variableName: "quarter", valueName: "score" });
await print(await some.dropNulls("score").select("name", "q3", label, "score").sort(["name", "quarter"]).collect());

// The same rows by hand: one frame per column, stacked with concat, which
// keeps the NULL score.
const parts = ["q1", "q2", "q3"].map((q) => scores.select("name", lit(q).alias("quarter"), col(q).alias("score")));
await print(await concat(parts).sort(["name", "quarter"]).collect());
