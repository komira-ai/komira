# How do I read many files matching a pattern into one table?

For Parquet, put the pattern in the path: `FROM read_parquet('./sales_*.parquet')` or `registerParquet("sales", "./sales_*.parquet")` reads every file it matches as one table. For CSV there is no pattern yet: name each file in `read_csv('<file>')` and stack them with `UNION ALL`.

<!-- include example.ts -->
```typescript
import { writeFileSync } from "node:fs";

import { Session, type Result } from "@komira-ai/komira";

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

// One Parquet file per month, all with the same columns, made by COPY over a
// query of literal rows, and a Parquet file that does not match the pattern.
await print(await s.sql(
  "COPY (SELECT 1 AS id, 'a' AS name, 25 AS amt UNION ALL SELECT 2, 'b', 35)" +
    " TO 'sales_jan.parquet' (FORMAT parquet)",
));
await print(await s.sql(
  "COPY (SELECT 3 AS id, 'c' AS name, 15 AS amt UNION ALL SELECT 4, 'd', 10)" +
    " TO 'sales_feb.parquet' (FORMAT parquet)",
));
await print(await s.sql(
  "COPY (SELECT 5 AS id, 'e' AS name, 5 AS amt UNION ALL SELECT 6, 'f', 45)" +
    " TO 'sales_mar.parquet' (FORMAT parquet)",
));
await print(await s.sql(
  "COPY (SELECT 9 AS id, 'skip' AS name, 90 AS amt) TO 'notes.parquet' (FORMAT parquet)",
));

// The same rows in CSV files.
writeFileSync("sales_jan.csv", "id,name,amt\n1,a,25\n2,b,35\n");
writeFileSync("sales_feb.csv", "id,name,amt\n3,c,15\n4,d,10\n");
writeFileSync("sales_mar.csv", "id,name,amt\n5,e,5\n6,f,45\n");

// Parquet: the pattern goes in the path, and every file it matches reads as
// one table. notes.parquet does not match.
await print(await s.sql(
  "SELECT id, name, amt FROM read_parquet('./sales_*.parquet') ORDER BY id",
));

// The files read as one table, so an aggregate runs over all of them.
await print(await s.sql(
  "SELECT count(*) AS n, sum(amt) AS total FROM read_parquet('./sales_*.parquet')",
));

// A pattern registers as one table too.
await s.registerParquet("sales", "./sales_*.parquet");
await print(await s.sql("SELECT count(*) AS n FROM sales"));

// CSV has no pattern yet: name each file and stack them with UNION ALL.
await print(await s.sql(
  "SELECT id, name, amt FROM (" +
    "SELECT id, name, amt FROM read_csv('sales_jan.csv')" +
    " UNION ALL SELECT id, name, amt FROM read_csv('sales_feb.csv')" +
    " UNION ALL SELECT id, name, amt FROM read_csv('sales_mar.csv')" +
    ") AS months ORDER BY id",
));

s.close();
```

Output:

<!-- include expected_output.txt -->
```text
Count
2
Count
2
Count
2
Count
1
id	name	amt
1	a	25
2	b	35
3	c	15
4	d	10
5	e	5
6	f	45
n	total
6	135
n
6
id	name	amt
1	a	25
2	b	35
3	c	15
4	d	10
5	e	5
6	f	45
```

## Notes

- It needs Node.js 22.18 or later, which runs a `.ts` file as it is written (`node example.ts`), and the package `@komira-ai/komira` with its peer `apache-arrow`.
- The Parquet files are made in the example itself, with `COPY (<query of literal rows>) TO '<file>' (FORMAT parquet)`, which answers one column, `Count`, with the number of rows it wrote (2, 2, 2 and 1). The CSV files are written with `writeFileSync`, because the package's `registerCsv` checks its arguments and then rejects with `UnsupportedOperation` today.
- `read_parquet('./sales_*.parquet')` reads every file the pattern matches as one table. `notes.parquet` sits beside them and is not read, because its name does not match. The files must have the same columns in the same types.
- The pattern names its folder, `./`, here the working folder: a pattern with no folder part, `sales_*.parquet`, matches no file today and fails with `PARQUET_GLOB_NO_MATCH`.
- `registerParquet("sales", "./sales_*.parquet")` takes the same pattern as one registered table, and so does `s.addSqlBinding("sales", files("./sales_*.parquet"))`, as the Python example binds it with `add_sql_binding` and `komira.files`.
- CSV and JSON Lines take no pattern today: `read_csv('sales_*.csv')` reads one file, and a pattern fails as a file that cannot be opened. DuckDB reads the whole set: komira-ai/komira#2385. `probe_glob_pattern.ts` beside this page tries that statement and must fail with the line in `probe_glob_pattern.error.txt`. The day it runs, this page's check goes red, and the page and the catalogue status change with it.
- `UNION ALL` stacks the rows of the CSV files, one `read_csv` per file. Its rows have no promised order, so the query sorts them.
- `toArrow()` gives an `apache-arrow` `Table`. An integer column is a 64-bit integer, which a row gives as a `bigint`; `String` writes it without the `n`. `sum(amt)` of an integer column prints as its digits.
- Rows come back in no promised order unless the query sorts them, so every query that returns more than one row ends in `ORDER BY`.

## Related

- [How do I read a CSV file?](../1-read-csv-file/page.md) (rank 1)
- [How do I read a Parquet file?](../15-read-parquet-file/page.md) (rank 15)
- [How do I concatenate (stack) tables with the same columns?](../18-concatenate-tables-same-columns/page.md) (rank 18)
- [How do I convert a folder of CSV files to Parquet?](../99-convert-folder-csv-files-parquet/page.md) (rank 99)
