# How do I compare two datasets and show the differences?

In the SQL text, `FULL JOIN` the two versions on their key and keep the rows with no partner or with different values; `EXCEPT` lists the whole rows of one version that the other does not hold.

<!-- include example.ts -->
```typescript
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
```

Output:

<!-- include expected_output.txt -->
```text
key_id	kind	old_qty	new_qty
1	removed	10	NULL
3	changed	7	9
4	added	NULL	3
5	changed	NULL	4
id
3
id	qty
1	10
3	7
5	NULL
id	qty
3	9
4	3
5	4
```

## Notes

- It needs Node.js 22.18 or later, which runs a `.ts` file as it is written (`node example.ts`), and the package `@komira-ai/komira` with its peer `apache-arrow`.
- The CSV files are read in the query, with `read_csv('<file>')`, where the Python example registers them with `register_csv`: the package's `registerCsv` checks its arguments and then rejects with `UnsupportedOperation` today.
- The Python example also answers the three questions on pandas-shaped frames (`isin` and `merge`); the TypeScript package has no frame API, so the example asks them in SQL.
- `coalesce` takes the key from whichever side has it, and `CASE` names the kind of difference. Row 2 is the same in both versions, so no query prints it.
- `o.qty <> n.qty` is NULL, not true, when either value is NULL, so on its own it misses row 5, whose old qty is missing (the second query). The first query adds two tests that catch a NULL on one side only. `IS DISTINCT FROM` says the same in two words in DuckDB, and is refused by name today (komira-ai/komira#1218).
- `EXCEPT` compares whole rows and returns distinct rows; `EXCEPT ALL` is refused (komira-ai/komira#1229). A row that changed is in both directions, with its old value and its new one: row 3, and row 5, whose (5, NULL) is not (5, 4).
- Rows come back in no promised order unless the query sorts them, so every query ends in `ORDER BY`.
- `toArrow()` gives an `apache-arrow` `Table`. An integer column of the CSV is a 64-bit integer, which a row gives as a `bigint`; `String` writes it without the `n`. A NULL comes back as `null`, which `print` writes as `NULL`.

## Related

- [How do I find rows in A that are not in B (anti-join)?](../69-anti-join-rows-in-a-not-in-b/page.md) (rank 69)
- [How do I join two tables on a key?](../10-join-two-tables-on-key/page.md) (rank 10)
- [How do I left join and keep unmatched rows?](../36-left-join-keep-unmatched-rows/page.md) (rank 36)
- [How do I join on multiple columns?](../73-join-multiple-columns/page.md) (rank 73)
