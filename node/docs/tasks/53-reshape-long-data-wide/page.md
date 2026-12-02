# How do I reshape long data to wide?

Use `PIVOT (max(score) FOR quarter IN ('q1', 'q2', 'q3'))` in the SQL text: one column per listed value, one row per value of the other columns. A `CASE WHEN` per column does the same by hand. The `PIVOT` statement that finds the columns in the data is not served yet.

<!-- include example.ts -->
```typescript
import { writeFileSync } from "node:fs";

import { Session, type Result } from "@komira-ai/komira";

// One row per name and quarter. Bo has no q2 and Cy no q3, and Cy has two q2
// rows.
writeFileSync(
  "scores.csv",
  "name,quarter,score\nAna,q1,10\nAna,q2,20\nAna,q3,30\nBo,q1,5\nBo,q3,7\nCy,q1,1\nCy,q2,2\nCy,q2,4\n",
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

// PIVOT: one column per listed quarter, one row per name. A name with no row
// for a quarter gets NULL; max keeps the larger of Cy's two q2 scores.
await print(await s.sql(
  "SELECT * FROM read_csv('scores.csv') PIVOT (max(score) FOR quarter IN ('q1', 'q2', 'q3'))" +
    " ORDER BY name",
));

// sum adds Cy's two q2 scores. q4, listed but in no row, is a column of NULLs.
await print(await s.sql(
  "SELECT * FROM read_csv('scores.csv') PIVOT (sum(score) FOR quarter IN ('q1', 'q2', 'q3', 'q4'))" +
    " ORDER BY name",
));

// The same table by hand: one aggregate over CASE WHEN per new column,
// grouped by the row key.
await print(await s.sql(
  "SELECT name," +
    " max(CASE WHEN quarter = 'q1' THEN score END) AS q1," +
    " max(CASE WHEN quarter = 'q2' THEN score END) AS q2," +
    " max(CASE WHEN quarter = 'q3' THEN score END) AS q3" +
    " FROM read_csv('scores.csv') GROUP BY name ORDER BY name",
));

s.close();
```

Output:

<!-- include expected_output.txt -->
```text
name	q1	q2	q3
Ana	10	20	30
Bo	5	NULL	7
Cy	1	4	NULL
name	q1	q2	q3	q4
Ana	10	20	30	NULL
Bo	5	NULL	7	NULL
Cy	1	6	NULL	NULL
name	q1	q2	q3
Ana	10	20	30
Bo	5	NULL	7
Cy	1	4	NULL
```

## Notes

- It needs Node.js 22.18 or later, which runs a `.ts` file as it is written (`node example.ts`), and the package `@komira-ai/komira` with its peer `apache-arrow`.
- The CSV file is read in the query, with `read_csv('scores.csv')`, where the Python example registers it with `register_csv`: the package's `registerCsv` checks its arguments and then rejects with `UnsupportedOperation` today.
- The Python example also reshapes with the pandas-shaped `merge` of one filtered frame per quarter; the TypeScript package has no frame API, so the example reshapes in SQL.
- `PIVOT` groups by every column it does not name: here `name`, since `quarter` is the `FOR` column and `score` is inside the aggregate. A name with no row for a quarter gets NULL (Bo has no `q2`, Cy has no `q3`).
- With more than one row per name and quarter, the aggregate decides what the cell holds: Cy's two `q2` scores give 4 with `max` and 6 with `sum`.
- The new columns are the values listed after `IN`, named by them. A value listed that is in no row still makes a column, of NULLs (`q4`).
- This form is partial: the `PIVOT` statement, `PIVOT read_csv('scores.csv') ON quarter USING max(score)`, whose new columns are the values found in the data, is refused by name today (komira-ai/komira#2606). `probe_pivot_statement.ts` beside this page tries it and must fail with the line in `probe_pivot_statement.error.txt`. The day it runs, this page's check goes red, and the page and the catalogue status change with it.
- `toArrow()` gives an `apache-arrow` `Table`. `max()` of an integer column is a 64-bit integer, which a row gives as a `bigint`, and `String` writes it without the `n`; `sum()` of one is a `DECIMAL(38, 0)`, and `String` writes its value as its digits.

## Related

- [How do I make a pivot table?](../51-make-pivot-table/page.md) (rank 51)
- [How do I melt (unpivot) wide data to long?](../52-melt-wide-data-long/page.md) (rank 52)
- [How do I cross-tabulate two columns?](../54-cross-tabulate-two-columns/page.md) (rank 54)
- [How do I group by a column and sum another column?](../4-group-by-column-and-sum/page.md) (rank 4)
