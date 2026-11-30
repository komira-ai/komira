import { writeFileSync } from "node:fs";

import { Session, type Result } from "@komira-ai/komira";

// A small CSV file of whole numbers: tenths is a length in tenths of a metre.
writeFileSync("items.csv", "id,tenths,qty\n1,25,3\n2,35,4\n3,100,5\n");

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

// CAST(x AS type) and x::type change a column's type. An integer goes to
// text with VARCHAR and to another integer width with INTEGER or BIGINT.
await print(await s.sql(
  "SELECT CAST(id AS VARCHAR) AS id_text, qty::BIGINT AS qty_big," +
    " CAST(qty AS INTEGER) AS qty_int FROM read_csv('items.csv') ORDER BY id",
));

// A number goes through DOUBLE and back to BIGINT: the cast to BIGINT
// rounds a half to the even integer, so 2.5 gives 2 and 3.5 gives 4.
await print(await s.sql(
  "SELECT id, CAST(CAST(tenths AS DOUBLE) / 10 AS BIGINT) AS metres" +
    " FROM read_csv('items.csv') ORDER BY id",
));

// Text goes to a number with the same cast, read as DuckDB reads it: a
// fraction rounds half away from zero, so '2.5' gives 3. CAST fails the
// query on text that is no number, and TRY_CAST answers NULL there instead.
await print(await s.sql(
  "SELECT CAST('12' AS BIGINT) AS twelve, CAST('2.5' AS BIGINT) AS rounded," +
    " TRY_CAST('n/a' AS BIGINT) AS not_a_number",
));

s.close();
