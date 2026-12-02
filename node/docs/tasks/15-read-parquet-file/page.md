# How do I read a Parquet file?

Name the file in the query with `read_parquet('file')`, or write its name in `FROM 'file.parquet'`.

<!-- include example.ts -->
```typescript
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

// A small Parquet file to read, made by COPY over a query of literal rows.
// NULLIF(0, 0) is an integer NULL, which Parquet stores as a null.
await print(await s.sql(
  "COPY (SELECT 3 AS id, 'Cy' AS name, NULLIF(0, 0) AS score" +
    " UNION ALL SELECT 1, 'Ana', 9 UNION ALL SELECT 2, 'Bo', 7)" +
    " TO 'people.parquet' (FORMAT parquet)",
));

// read_parquet names the file in the query. A null in the file reads as NULL.
await print(await s.sql("SELECT * FROM read_parquet('people.parquet') ORDER BY id"));

// Choose the columns in the SELECT list.
await print(await s.sql("SELECT name FROM read_parquet('people.parquet') ORDER BY name"));

// A file name in FROM reads it too.
await print(await s.sql("SELECT count(*) AS n FROM 'people.parquet'"));

s.close();
```

Output:

<!-- include expected_output.txt -->
```text
Count
3
id	name	score
1	Ana	9
2	Bo	7
3	Cy	NULL
name
Ana
Bo
Cy
n
3
```

## Notes

- It needs Node.js 22.18 or later, which runs a `.ts` file as it is written (`node example.ts`), and the package `@komira-ai/komira` with its peer `apache-arrow`.
- The Parquet file is made in the example itself: `COPY (<query of literal rows>) TO 'people.parquet' (FORMAT parquet)`, run through `s.sql`, writes one file and answers one column, `Count`, with the number of rows it wrote (3).
- The file is read in the query, with `read_parquet('people.parquet')` or `FROM 'people.parquet'`, where the Python example binds it to the name `people` with `add_sql_binding`. The package's `registerParquet` registers a file as a table too, but this example does not use it.
- A missing value is written `NULLIF(0, 0)`, an integer NULL, which Parquet stores as a null and `read_parquet` reads back as NULL. A bare `NULL` in a `SELECT` list is refused by name today: komira's SQL has a typed NULL for an integer or a float column only, so the example's file holds no missing text value.
- `toArrow()` gives an `apache-arrow` `Table`. An integer column is a 64-bit integer, which a row gives as a `bigint`; `String` writes it without the `n`. The example's scores are whole numbers, so they print the same bytes as in the Python example.
- Rows come back in no promised order unless the query sorts them, so every query that returns more than one row ends in `ORDER BY`.

## Related

- [How do I read a CSV file?](../1-read-csv-file/page.md) (rank 1)
- [How do I read many files matching a pattern into one table?](../19-read-many-files-matching-pattern-table/page.md) (rank 19)
- [How do I read a JSON file and write the records to a database?](../22-read-json-file-write-records-database/page.md) (rank 22)
- [How do I look at the first rows, row count and columns of a dataset?](../5-look-at-first-rows-and-columns/page.md) (rank 5)
