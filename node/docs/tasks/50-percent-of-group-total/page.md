# How do I compute each row's percent of its group total?

Divide by a window `SUM(...) OVER (PARTITION BY group)` in the same `SELECT` of the SQL text: it puts the group's total beside every row. Round to decimals in TypeScript, with `toFixed`, when printing.

<!-- include example.ts -->
```typescript
import { writeFileSync } from "node:fs";

import { Session, type Result } from "@komira-ai/komira";

writeFileSync(
  "sales.csv",
  "region,rep,amount\neast,Ana,120\neast,Bo,80\nwest,Cy,50\nwest,Di,150\nwest,Ed,100\nnorth,Flo,200\n",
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

// SUM(amount) OVER (PARTITION BY region) is each row's group total, beside
// the row, and the division reads it in the same SELECT. round() gives a
// whole percent, a DOUBLE, which the cast makes an integer.
await print(await s.sql(
  "SELECT region, rep, amount, SUM(amount) OVER (PARTITION BY region) AS total," +
    " CAST(round(amount * 100.0 / SUM(amount) OVER (PARTITION BY region)) AS BIGINT) AS pct" +
    " FROM read_csv('sales.csv') ORDER BY region, rep",
));

// The percent with its decimals, a DOUBLE, rounded to one decimal when
// printing: a row gives a DOUBLE as a number, and toFixed(1) writes it.
const shares = await (await s.sql(
  "SELECT rep, amount * 100.0 / SUM(amount) OVER (PARTITION BY region) AS pct" +
    " FROM read_csv('sales.csv') ORDER BY rep",
)).toArrow();
console.log("rep\tpct");
for (const row of shares) {
  const rep: unknown = row["rep"];
  const pct: unknown = row["pct"];
  console.log(`${String(rep)}\t${Number(pct).toFixed(1)}`);
}

// OVER () with no partition is the grand total: each row's percent of all.
await print(await s.sql(
  "SELECT rep, amount, CAST(round(amount * 100.0 / SUM(amount) OVER ()) AS BIGINT) AS pct_of_all" +
    " FROM read_csv('sales.csv') ORDER BY rep",
));

s.close();
```

Output:

<!-- include expected_output.txt -->
```text
region	rep	amount	total	pct
east	Ana	120	200	60
east	Bo	80	200	40
north	Flo	200	200	100
west	Cy	50	300	17
west	Di	150	300	50
west	Ed	100	300	33
rep	pct
Ana	60.0
Bo	40.0
Cy	16.7
Di	50.0
Ed	33.3
Flo	100.0
rep	amount	pct_of_all
Ana	120	17
Bo	80	11
Cy	50	7
Di	150	21
Ed	100	14
Flo	200	29
```

## Notes

- It needs Node.js 22.18 or later, which runs a `.ts` file as it is written (`node example.ts`), and the package `@komira-ai/komira` with its peer `apache-arrow`.
- The CSV file is read in the query, with `read_csv('sales.csv')`, where the Python example registers it with `register_csv`: the package's `registerCsv` checks its arguments and then rejects with `UnsupportedOperation` today.
- The Python example also divides by the pandas-shaped `groupby(...).transform("sum")`; the TypeScript package has no frame API, so the example does it in SQL.
- Each row stays: the window puts the group total beside every row, unlike `GROUP BY`, which collapses the rows. A window function can sit inside any `SELECT` expression, as in `amount * 100.0 / SUM(amount) OVER (PARTITION BY region)`.
- `OVER ()`, with no partition, is the total of every row: the last query gives each row's percent of all sales.
- This form is partial: SQL `round(x, 1)`, with a digit count, is refused today, since the engine has only the one-argument `round` (komira-ai/komira#2381). `probe_round_digits.ts` beside this page tries it and must fail with the line in `probe_round_digits.error.txt`. The day it runs, this page's check goes red, and the page and the catalogue status change with it.
- So the query keeps the percent's decimals, and the example rounds it when printing: a `DOUBLE` column gives a `number`, and `toFixed(1)` writes it with one decimal. `String` would write `60` where the Python example prints `60.0`, and `16.666666666666668` for Cy.
- `round()` with one argument gives a whole percent as a `DOUBLE`, which `CAST(... AS BIGINT)` makes a 64-bit integer: a row gives it as a `bigint`, and `String` writes it without the `n`.
- Rows come back in no promised order unless the query sorts them, so every query ends in `ORDER BY`.

## Related

- [How do I count rows per group?](../35-count-rows-per-group/page.md) (rank 35)
- [How do I compute a running total per group?](../48-compute-running-total-per-group/page.md) (rank 48)
- [How do I rank rows within a group?](../49-rank-rows-within-group/page.md) (rank 49)
- [How do I group by a column and sum another column?](../4-group-by-column-and-sum/page.md) (rank 4)
