import { writeFileSync } from "node:fs";

import { Session, type Result } from "@komira-ai/komira";

// Two versions of a small stock table, keyed by id. Row 5's old qty is
// missing: an empty field reads as NULL.
writeFileSync("stock_old.csv", "id,qty\n1,10\n2,5\n3,7\n5,\n");
writeFileSync("stock_new.csv", "id,qty\n2,5\n3,9\n4,3\n5,4\n");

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

// A FULL JOIN on the key lines the versions up. A row with no partner was
// removed or added; a row whose two values differ changed. The last two
// tests catch a NULL against a number, which <> does not.
await print(await s.sql(
  "SELECT coalesce(o.id, n.id) AS key_id," +
    " CASE WHEN n.id IS NULL THEN 'removed' WHEN o.id IS NULL THEN 'added' ELSE 'changed' END AS kind," +
    " o.qty AS old_qty, n.qty AS new_qty" +
    " FROM read_csv('stock_old.csv') AS o FULL JOIN read_csv('stock_new.csv') AS n ON o.id = n.id" +
    " WHERE o.id IS NULL OR n.id IS NULL OR o.qty <> n.qty" +
    " OR (o.qty IS NULL AND n.qty IS NOT NULL) OR (o.qty IS NOT NULL AND n.qty IS NULL)" +
    " ORDER BY key_id",
));

// o.qty <> n.qty alone is NULL, not true, when one side is NULL: it finds
// row 3 and misses row 5.
await print(await s.sql(
  "SELECT o.id AS id" +
    " FROM read_csv('stock_old.csv') AS o JOIN read_csv('stock_new.csv') AS n ON o.id = n.id" +
    " WHERE o.qty <> n.qty ORDER BY id",
));

// EXCEPT compares whole rows: the rows of one version that the other does
// not hold.
await print(await s.sql(
  "SELECT id, qty FROM read_csv('stock_old.csv')" +
    " EXCEPT SELECT id, qty FROM read_csv('stock_new.csv') ORDER BY id",
));
await print(await s.sql(
  "SELECT id, qty FROM read_csv('stock_new.csv')" +
    " EXCEPT SELECT id, qty FROM read_csv('stock_old.csv') ORDER BY id",
));

s.close();
