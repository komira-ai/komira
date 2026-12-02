import { writeFileSync } from "node:fs";

import { Session, type Result } from "@komira-ai/komira";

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

const s = new Session();

// NULLIF(value, placeholder) is NULL where the value equals the placeholder.
await print(await s.sql(
  "SELECT name, NULLIF(score, -1) AS score FROM read_csv('contacts.csv') ORDER BY name",
));

// Several placeholders at once: CASE WHEN ... IN (...) THEN NULL.
await print(await s.sql(
  "SELECT name, CASE WHEN score IN (-1, -99) THEN NULL ELSE score END AS score" +
    " FROM read_csv('contacts.csv') ORDER BY name",
));

// The NULLs are real: count, min and sum skip them, where min over the
// placeholders finds -99.
const clean = "CASE WHEN score IN (-1, -99) THEN NULL ELSE score END";
await print(await s.sql(
  "SELECT count(*) AS n_rows," +
    ` count(${clean}) AS n_scores,` +
    " min(score) AS min_raw," +
    ` min(${clean}) AS min_score,` +
    ` sum(${clean}) AS total` +
    " FROM read_csv('contacts.csv')",
));

s.close();
