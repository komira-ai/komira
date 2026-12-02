# How do I compute a rolling average?

Average over a window of rows: `avg(sales) OVER (ORDER BY day_no ROWS BETWEEN 2 PRECEDING AND CURRENT ROW)` is the mean of each row and the two rows before it.

<!-- include example.ts -->
```typescript
import { writeFileSync } from "node:fs";

import { Session } from "@komira-ai/komira";

writeFileSync("sales.csv", "day_no,sales\n1,10\n2,20\n3,60\n4,40\n5,50\n");

// A row gives a DOUBLE as a number: write it with one decimal, and a null
// as NULL.
function fixed1(v: unknown): string {
  return v == null ? "NULL" : Number(v).toFixed(1);
}

const s = new Session();

// avg over the row and the two before it, in day order: the first rows
// average over the rows there are.
const rolled = await (await s.sql(
  "SELECT day_no, sales," +
    " avg(sales) OVER (ORDER BY day_no ROWS BETWEEN 2 PRECEDING AND CURRENT ROW) AS avg3" +
    " FROM read_csv('sales.csv') ORDER BY day_no",
)).toArrow();
console.log("day_no\tsales\tavg3");
for (const row of rolled) {
  console.log(`${String(row["day_no"])}\t${String(row["sales"])}\t${fixed1(row["avg3"])}`);
}

// NULL until the window is full: count over the same window says how many
// rows the average read, and a CASE with no ELSE is NULL where it is not 3.
const full = await (await s.sql(
  "SELECT day_no," +
    " CASE WHEN count(sales) OVER (ORDER BY day_no ROWS BETWEEN 2 PRECEDING AND CURRENT ROW) = 3" +
    " THEN avg(sales) OVER (ORDER BY day_no ROWS BETWEEN 2 PRECEDING AND CURRENT ROW) END AS avg3" +
    " FROM read_csv('sales.csv') ORDER BY day_no",
)).toArrow();
console.log("day_no\tavg3");
for (const row of full) {
  console.log(`${String(row["day_no"])}\t${fixed1(row["avg3"])}`);
}

s.close();
```

Output:

<!-- include expected_output.txt -->
```text
day_no	sales	avg3
1	10	10.0
2	20	15.0
3	60	30.0
4	40	40.0
5	50	50.0
day_no	avg3
1	NULL
2	NULL
3	30.0
4	40.0
5	50.0
```

## Notes

- It needs Node.js 22.18 or later, which runs a `.ts` file as it is written (`node example.ts`), and the package `@komira-ai/komira` with its peer `apache-arrow`.
- The CSV file is read in the query, with `read_csv('sales.csv')`, where the Python example registers it with `register_csv`: the package's `registerCsv` checks its arguments and then rejects with `UnsupportedOperation` today. The Python example also shows the pandas-shaped `rolling(3).mean()`; the TypeScript package has no frame API, so both averages here are SQL.
- The window is the row and the two rows before it in the `ORDER BY`, so the first two rows average over fewer than three values: day 2's 15.0 is the mean of 10 and 20, as pandas' `rolling(3, min_periods=1)` gives. `ROWS` counts rows, not days, so a day missing from the data does not widen the window.
- The second query is NULL until the window is full, as pandas' `rolling(3)` is: `count(sales)` over the same window is the number of values the average read, and a `CASE` with no `ELSE` answers NULL where that is not 3.
- `avg` of an integer column is a `DOUBLE`, which a row gives as a `number`; `String` would write 15.0 as `15`, so the example writes it with `toFixed(1)`, and a null as `NULL`. An integer column is a 64-bit integer, which a row gives as a `bigint`; `String` writes it without the `n`.
- `PARTITION BY` in the `OVER` clause starts the window again for each group, as the running total of rank 48 does.
- Rows come back in no promised order unless the query sorts them, so both queries end in `ORDER BY`.

## Related

- [How do I compute a running total per group?](../48-compute-running-total-per-group/page.md) (rank 48)
- [How do I compare each row with the previous row (lag, lead, change)?](../77-compare-row-previous-row/page.md) (rank 77)
- [How do I group by month or week?](../80-group-month-week/page.md) (rank 80)
