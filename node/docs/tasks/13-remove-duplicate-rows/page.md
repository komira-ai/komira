# How do I remove duplicate rows?

Use `SELECT DISTINCT` to drop the rows that are equal on every column. To keep one whole row per value of some columns, number the rows with `row_number() OVER (PARTITION BY ...)` in a derived table and keep number 1.

<!-- include example.ts -->
```typescript
import { writeFileSync } from "node:fs";

import { Session, type Result } from "@komira-ai/komira";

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

const s = new Session();

// DISTINCT drops the rows that are equal on every column.
await print(await s.sql(
  "SELECT DISTINCT id, name, city FROM read_csv('people.csv') ORDER BY id",
));

// One row per name: number the rows of each name in a derived table, and
// keep number 1 in the outer query. ORDER BY in the window chooses which
// row of a name is kept.
await print(await s.sql(
  "SELECT id, name, city FROM (" +
    " SELECT id, name, city," +
    " row_number() OVER (PARTITION BY name ORDER BY id) AS n" +
    " FROM read_csv('people.csv')" +
    ") d WHERE n = 1 ORDER BY id",
));

// Keep only the rows that no other row equals: group on every column and
// keep the groups of one row.
await print(await s.sql(
  "SELECT id, name, city FROM read_csv('people.csv')" +
    " GROUP BY id, name, city HAVING count(*) = 1 ORDER BY id",
));

// How many rows are left once the copies are dropped.
await print(await s.sql(
  "SELECT count(*) AS rows_kept FROM" +
    " (SELECT DISTINCT id, name, city FROM read_csv('people.csv')) d",
));

// Only the names: select the column first.
await print(await s.sql(
  "SELECT DISTINCT name FROM read_csv('people.csv') ORDER BY name",
));

s.close();
```

Output:

<!-- include expected_output.txt -->
```text
id	name	city
1	Ana	Oslo
2	Bo	Rome
3	Cy	Oslo
4	Ana	Lima
id	name	city
1	Ana	Oslo
2	Bo	Rome
3	Cy	Oslo
id	name	city
3	Cy	Oslo
4	Ana	Lima
rows_kept
4
name
Ana
Bo
Cy
```

## Notes

- It needs Node.js 22.18 or later, which runs a `.ts` file as it is written (`node example.ts`), and the package `@komira-ai/komira` with its peer `apache-arrow`.
- The CSV file is read in the query, with `read_csv('people.csv')`, where the Python example registers it with `register_csv`: the package's `registerCsv` checks its arguments and then rejects with `UnsupportedOperation` today. Rows 1 and 2 are written twice in the file.
- `SELECT DISTINCT id, name, city` compares every column, so the two copies of row 1 and of row 2 become one each and four rows are left. Rows 1 and 4 share a name but differ in city, so both stay.
- To keep one whole row per value of some columns, number the rows of each value with `row_number() OVER (PARTITION BY name ORDER BY id)` in a derived table and filter on `n = 1` in the outer query. The `ORDER BY` inside the window chooses which row of a name survives: here the lowest id, so Ana keeps row 1.
- `GROUP BY` on every column with `HAVING count(*) = 1` keeps only the rows that no other row equals: rows 3 and 4, since rows 1 and 2 each have a copy.
- `SELECT DISTINCT ON (...)` is refused by name today, and so is the `QUALIFY` clause: write the window in a derived table and filter it from the outer query, as the example does.
- `toArrow()` gives an `apache-arrow` `Table`. An integer column is a 64-bit integer, which a row gives as a `bigint`; `String` writes it without the `n`.
- Rows come back in no promised order unless the query sorts them, so every query that returns more than one row ends in `ORDER BY`.

## Related

- [How do I drop rows with missing values?](../7-drop-rows-missing-values/page.md) (rank 7)
- [How do I count how many times each value appears?](../9-count-each-value/page.md) (rank 9)
- [How do I concatenate (stack) tables with the same columns?](../18-concatenate-tables-same-columns/page.md) (rank 18)
- How do I validate data: nulls, uniqueness, ranges? (rank 59)
