# How do I look at the first rows, row count and columns of a dataset?

Count the rows with `count(*)`, take the first rows with `ORDER BY ... LIMIT n`, and read the column names from a `LIMIT 0` query over the file.

<!-- include example.ts -->
```typescript
import { writeFileSync } from "node:fs";

import { Session, type Result } from "@komira-ai/komira";

// A small CSV file: the last fare is empty, so it reads as NULL.
writeFileSync("trips.csv", "id,city,km,fare\n1,Oslo,3,12.5\n2,Lima,8,20.0\n3,Oslo,5,7.5\n4,Rome,2,30.0\n5,Lima,11,\n");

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

// The row count: count(*) counts the rows. read_csv reads the file in
// the query itself.
await print(await s.sql("SELECT count(*) AS n FROM read_csv('trips.csv')"));

// The first rows: ORDER BY with LIMIT. Without ORDER BY, LIMIT returns
// some rows, not the first ones.
await print(await s.sql("SELECT * FROM read_csv('trips.csv') ORDER BY id LIMIT 2"));

// The columns: LIMIT 0 returns no rows, and the result still names the
// columns of the file.
await print(await s.sql("SELECT * FROM read_csv('trips.csv') LIMIT 0"));

// count(column) counts the values that are not NULL, so it shows the
// missing fare.
await print(await s.sql("SELECT count(*) AS rows_total, count(fare) AS fare_values FROM read_csv('trips.csv')"));

s.close();
```

Output:

<!-- include expected_output.txt -->
```text
n
5
id	city	km	fare
1	Oslo	3	12.5
2	Lima	8	20
id	city	km	fare
rows_total	fare_values
5	4
```

## Notes

- It needs Node.js 22.18 or later, which runs a `.ts` file as it is written (`node example.ts`), and the package `@komira-ai/komira` with its peer `apache-arrow`.
- The CSV file is written with `writeFileSync` and read in the query, with `read_csv('<file>')`, where the Python example registers it with `register_csv`: the package's `registerCsv` checks its arguments and then rejects with `UnsupportedOperation` today.
- `count(*)` counts the rows and `count(fare)` counts the values that are not NULL, so it shows the missing fare: 4 values in 5 rows. The count is a 64-bit integer, which a row gives as a `bigint`; `String` writes it without the `n`.
- `LIMIT` with no `ORDER BY` returns some rows, not the first ones. Sort first, with keys that leave no ties among the rows you keep.
- `SELECT * FROM read_csv('trips.csv') LIMIT 0` returns no rows, so the printed result is the line of column names alone. `DESCRIBE` is not supported today.
- `fare` is a double. `String` writes the double 20.0 as `20`, where Python prints `20.0`; 12.5 prints as `12.5` in both.

## Related

- [How do I read a CSV file?](../1-read-csv-file/page.md) (rank 1)
- [How do I sort rows by one or more columns?](../8-sort-rows-by-columns/page.md) (rank 8)
- [How do I compute summary statistics of a column?](../24-compute-summary-statistics-column/page.md) (rank 24)
- [How do I count the rows of a table?](../62-count-rows-table/page.md) (rank 62)
