# How do I melt (unpivot) wide data to long?

Use `UNPIVOT (score FOR quarter IN (q1, q2, q3))` in the SQL text: one row per listed column, the column's name in `quarter` and its value in `score`. `UNPIVOT INCLUDE NULLS` also keeps the rows whose value is NULL.

<!-- include example.ts -->
```typescript
import { writeFileSync } from "node:fs";

import { Session, type Result } from "@komira-ai/komira";

// One row per name, one column per quarter. Bo has no q2 score: the field is
// empty, which read_csv reads as NULL.
writeFileSync("scores.csv", "name,q1,q2,q3\nAna,10,20,30\nBo,5,,7\nCy,1,2,3\n");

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

// UNPIVOT: one row per name and listed column. The column's name goes into
// quarter and its value into score; a NULL score gives no row.
await print(await s.sql(
  "SELECT * FROM read_csv('scores.csv') UNPIVOT (score FOR quarter IN (q1, q2, q3))" +
    " ORDER BY name, quarter",
));

// INCLUDE NULLS keeps Bo's missing q2 as a row with a NULL score.
await print(await s.sql(
  "SELECT * FROM read_csv('scores.csv') UNPIVOT INCLUDE NULLS (score FOR quarter IN (q1, q2, q3))" +
    " ORDER BY name, quarter",
));

// AS gives a column's row its own label, and a column not listed (q3) stays
// a column, repeated on each of its name's rows.
await print(await s.sql(
  "SELECT * FROM read_csv('scores.csv') UNPIVOT (score FOR quarter IN (q1 AS 'first', q2 AS 'second'))" +
    " ORDER BY name, quarter",
));

// The same rows by hand: one SELECT per column, stacked with UNION ALL, which
// keeps the NULL score.
await print(await s.sql(
  "SELECT name, 'q1' AS quarter, q1 AS score FROM read_csv('scores.csv')" +
    " UNION ALL SELECT name, 'q2', q2 FROM read_csv('scores.csv')" +
    " UNION ALL SELECT name, 'q3', q3 FROM read_csv('scores.csv')" +
    " ORDER BY name, quarter",
));

s.close();
```

Output:

<!-- include expected_output.txt -->
```text
name	quarter	score
Ana	q1	10
Ana	q2	20
Ana	q3	30
Bo	q1	5
Bo	q3	7
Cy	q1	1
Cy	q2	2
Cy	q3	3
name	quarter	score
Ana	q1	10
Ana	q2	20
Ana	q3	30
Bo	q1	5
Bo	q2	NULL
Bo	q3	7
Cy	q1	1
Cy	q2	2
Cy	q3	3
name	q3	quarter	score
Ana	30	first	10
Ana	30	second	20
Bo	7	first	5
Cy	3	first	1
Cy	3	second	2
name	quarter	score
Ana	q1	10
Ana	q2	20
Ana	q3	30
Bo	q1	5
Bo	q2	NULL
Bo	q3	7
Cy	q1	1
Cy	q2	2
Cy	q3	3
```

## Notes

- It needs Node.js 22.18 or later, which runs a `.ts` file as it is written (`node example.ts`), and the package `@komira-ai/komira` with its peer `apache-arrow`.
- The CSV file is read in the query, with `read_csv('scores.csv')`, where the Python example registers it with `register_csv`: the package's `registerCsv` checks its arguments and then rejects with `UnsupportedOperation` today.
- Bo's `q2` field is empty in the file, and `read_csv` reads it as NULL.
- The Python example also melts with the pandas-shaped `melt` and the polars-shaped `unpivot`; the TypeScript package has no frame API, so the example unpivots in SQL.
- `UNPIVOT` keeps every column it does not list (`name`, and `q3` in the third statement), then adds the name column (`quarter`, holding each listed column's name, or its `AS` label) and the value column (`score`).
- `UNPIVOT` leaves out a NULL value (Bo has no `q2` row), as DuckDB does. `UNPIVOT INCLUDE NULLS (...)` keeps it as a row with a NULL score, and so does the `UNION ALL` form.
- The listed columns must be of one type: `UNPIVOT` over columns of different types is refused by name, where DuckDB would cast them to a common type. Cast them to one type first.
- The `UNPIVOT` statement, `UNPIVOT t ON c1, c2 INTO NAME n VALUE v`, is refused by name; the `UNPIVOT` clause above does the same.
- Rows come back in no promised order unless the query sorts them: add `ORDER BY`.
- `toArrow()` gives an `apache-arrow` `Table`. A `BIGINT` is a 64-bit integer, which a row gives as a `bigint`, and `String` writes it without the `n`.

## Related

- [How do I make a pivot table?](../51-make-pivot-table/page.md) (rank 51)
- [How do I reshape long data to wide?](../53-reshape-long-data-wide/page.md) (rank 53)
- [How do I cross-tabulate two columns?](../54-cross-tabulate-two-columns/page.md) (rank 54)
- [How do I rename columns?](../16-rename-columns/page.md) (rank 16)
