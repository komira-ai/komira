# How do I standardize inconsistent category spellings?

Trim and lower-case the column in the SQL text, then map the remaining misspellings with a lookup table joined in or a `CASE`.

<!-- include example.ts -->
```typescript
import { writeFileSync } from "node:fs";

import { Session, type Result } from "@komira-ai/komira";

// Sales whose category is spelled several ways. The quotes keep the spaces
// at the ends of the values.
writeFileSync(
  "sales.csv",
  "id,category,amount\n" +
    "1,Books,10\n" +
    '2,"  books",20\n' +
    '3,"BOOKS ",5\n' +
    "4,Toys,7\n" +
    "5,toys,8\n" +
    "6,Tys,3\n" +
    "7,Games,4\n" +
    "8,games,6\n",
);
// A table of known misspellings and what each should become.
writeFileSync("fixes.csv", "raw,clean\ntys,toys\n");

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

// The spellings as they are, each between brackets to show its spaces:
// eight values for three categories.
await print(await s.sql(
  "SELECT concat('[', category, ']') AS category, count(*) AS n" +
    " FROM read_csv('sales.csv') GROUP BY category ORDER BY category",
));

// trim and lower, then map the known misspellings through the lookup
// table: LEFT JOIN keeps every sale, and coalesce keeps the cleaned value
// where the table has no fix for it.
await print(await s.sql(
  "SELECT coalesce(f.clean, c.category) AS category, sum(c.amount) AS total" +
    " FROM (SELECT lower(trim(category)) AS category, amount FROM read_csv('sales.csv')) AS c" +
    " LEFT JOIN read_csv('fixes.csv') AS f ON c.category = f.raw" +
    " GROUP BY 1 ORDER BY 1",
));

// For a few fixes, a CASE does it without a table.
await print(await s.sql(
  "SELECT category, count(*) AS n FROM" +
    " (SELECT CASE WHEN lower(trim(category)) = 'tys' THEN 'toys'" +
    " ELSE lower(trim(category)) END AS category FROM read_csv('sales.csv')) AS cleaned" +
    " GROUP BY category ORDER BY category",
));

s.close();
```

Output:

<!-- include expected_output.txt -->
```text
category	n
[  books]	1
[BOOKS ]	1
[Books]	1
[Games]	1
[Toys]	1
[Tys]	1
[games]	1
[toys]	1
category	total
books	35
games	10
toys	18
category	n
books	3
games	2
toys	3
```

## Notes

- It needs Node.js 22.18 or later, which runs a `.ts` file as it is written (`node example.ts`), and the package `@komira-ai/komira` with its peer `apache-arrow`.
- The CSV files are read in the query, with `read_csv('sales.csv')` and `read_csv('fixes.csv')`, where the Python example registers them with `register_csv`: the package's `registerCsv` checks its arguments and then rejects with `UnsupportedOperation` today.
- The quotes around `"  books"` and `"BOOKS "` in the CSV text keep the spaces at their ends in the values.
- The Python example also cleans the column with the pandas-shaped `.str.replace(...)` and `.str.lower()`; the TypeScript package has no frame API, so the example does it in SQL.
- The first query shows the spellings as they are, each between brackets so that its spaces show: eight values for three categories.
- `trim()` removes the spaces at both ends and `lower()` fixes the case, so `Books`, `  books` and `BOOKS ` become `books` and group together.
- A lookup table (`fixes.csv`, joined with `LEFT JOIN` and `coalesce`) turns known misspellings into the right value and leaves every other value as cleaned; a `CASE` does the same for a few fixes.
- The `sum()` of an integer column is a `DECIMAL(38, 0)` (DuckDB's is a 128-bit integer, which Arrow has no type for), and both the Python lines and the TypeScript lines print it as its digits.
- `toArrow()` gives an `apache-arrow` `Table`. An integer column of the CSV, and `count(*)`, is a 64-bit integer, which a row gives as a `bigint`; `String` writes it without the `n`.
- Rows come back in no promised order unless the query sorts them, so every query ends in `ORDER BY`.

## Related

- [How do I lowercase, trim and replace text in a column?](../42-lowercase-trim-replace-text-column/page.md) (rank 42)
- [How do I add a column with if/else (case when) logic?](../30-add-column-if-else-logic/page.md) (rank 30)
- [How do I find (not drop) duplicate rows?](../57-find-duplicate-rows/page.md) (rank 57)
- How do I replace specific values such as 'N/A' with null? (rank 55)
