import { writeFileSync } from "node:fs";

import { Session, type Result } from "@komira-ai/komira";

// A missing age, a missing name, an id used twice, ages outside 0..120, and
// one at 120. An empty field reads as NULL.
writeFileSync(
  "people.csv",
  "id,name,age\n1,Ana,34\n2,Bo,\n3,Cy,29\n3,Di,150\n5,,41\n6,Ed,-2\n7,Flo,120\n",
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

// One query per rule; each counts the rows that break it, and 0 means the
// rule holds.
const checks: [string, string][] = [
  ["id is null", "SELECT count(*) AS bad FROM read_csv('people.csv') WHERE id IS NULL"],
  ["name is null", "SELECT count(*) AS bad FROM read_csv('people.csv') WHERE name IS NULL"],
  ["age is null", "SELECT count(*) AS bad FROM read_csv('people.csv') WHERE age IS NULL"],
  [
    "age outside 0..120",
    "SELECT count(*) AS bad FROM read_csv('people.csv') WHERE age < 0 OR age > 120",
  ],
  [
    "id repeated",
    "SELECT count(*) AS bad FROM" +
      " (SELECT id FROM read_csv('people.csv') GROUP BY id HAVING count(*) > 1) AS d",
  ],
];

const s = new Session();

// count(*) is a 64-bit integer, which a row gives as a bigint.
for (const [rule, sql] of checks) {
  const table = await (await s.sql(sql)).toArrow();
  const bad: unknown = table.get(0)?.["bad"];
  console.log(`${bad === 0n ? "ok  " : "FAIL"} ${rule}: ${String(bad)}`);
}

// The rows that break the null and range rules, not just their count.
await print(await s.sql(
  "SELECT id, name, age FROM read_csv('people.csv')" +
    " WHERE name IS NULL OR age IS NULL OR age < 0 OR age > 120 ORDER BY id, name",
));

// The rows whose id is used more than once, from a window count.
await print(await s.sql(
  "SELECT id, name, age FROM" +
    " (SELECT id, name, age, count(*) OVER (PARTITION BY id) AS n FROM read_csv('people.csv')) AS counted" +
    " WHERE n > 1 ORDER BY id, name",
));

s.close();
