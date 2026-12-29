import { writeFileSync } from "node:fs";

import { Session, type Result } from "@komira-ai/komira";

writeFileSync(
  "visits.csv",
  "visit_id,city\n1,Oslo\n2,Lima\n3,Oslo\n4,Pune\n5,Lima\n6,Oslo\n7,Rome\n",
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

// GROUP BY the column, count(*) the rows. Pune and Rome both appear once,
// so the city is a second sort key and the order is fixed.
await print(await s.sql(
  "SELECT city, count(*) AS n FROM read_csv('visits.csv')" +
    " GROUP BY city ORDER BY n DESC, city",
));

// count(*) counts every row, and count(DISTINCT city) the values.
await print(await s.sql(
  "SELECT count(*) AS visits, count(DISTINCT city) AS cities" +
    " FROM read_csv('visits.csv')",
));

s.close();
