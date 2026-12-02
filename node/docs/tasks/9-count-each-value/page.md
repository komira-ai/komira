# How do I count how many times each value appears?

Group by the column and count the rows: `SELECT city, count(*) AS n FROM read_csv('visits.csv') GROUP BY city ORDER BY n DESC, city` gives one row per value with its count.

<!-- include example.ts -->
```typescript
import { writeFileSync } from "node:fs";

import { Session, type Result } from "@komira-ai/komira";

writeFileSync(
  "visits.csv",
  "visit_id,city\n1,Oslo\n2,Lima\n3,Oslo\n4,Pune\n5,Lima\n6,Oslo\n7,Rome\n",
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

// GROUP BY the column, count(*) the rows. Pune and Rome both appear once,
// so the city is a second sort key and the order is fixed.
await print(await s.sql(
  "SELECT city, count(*) AS n FROM read_csv('visits.csv')" +
    " GROUP BY city ORDER BY n DESC, city",
));

// count(*) counts every row, and count(DISTINCT city) the values.
await print(await s.sql(
  "SELECT count(*) AS visits, count(DISTINCT city) AS cities" +
    " FROM read_csv('visits.csv')",
));

s.close();
```

Output:

<!-- include expected_output.txt -->
```text
city	n
Oslo	3
Lima	2
Pune	1
Rome	1
visits	cities
7	4
```

## Notes

- It needs Node.js 22.18 or later, which runs a `.ts` file as it is written (`node example.ts`), and the package `@komira-ai/komira` with its peer `apache-arrow`.
- The CSV file is read in the query, with `read_csv('visits.csv')`, where the Python example registers it with `register_csv`: the package's `registerCsv` checks its arguments and then rejects with `UnsupportedOperation` today.
- No `GROUP BY` promises a row order, so the query sorts. Rows with the same count have no promised order among themselves, so the city is a second sort key, as the example does: Pune and Rome both appear once.
- `count(*)` counts every row of a group, and `count(DISTINCT city)` the distinct values, as the second query shows. `count(city)` counts the rows where `city` is not NULL.
- `GROUP BY` counts NULL as a value of its own, so a row with no city appears as one group with a `NULL` city.
- `toArrow()` gives an `apache-arrow` `Table`. `count(*)` is a 64-bit integer, which a row gives as a `bigint`; `String` writes it without the `n`, so 3 prints as `3`, as in Python. A float such as 7.0 would print as `7` here, where Python prints `7.0`; this example prints none.
- The Python example also counts with the pandas-shaped `groupby(...).size()` and the polars-shaped `group_by(...).len()`; the package has no frame API, so those have no counterpart here. The SQL query is the equivalent.

## Related

- [How do I group by a column and sum another column?](../4-group-by-column-and-sum/page.md) (rank 4)
- [How do I sort rows by one or more columns?](../8-sort-rows-by-columns/page.md) (rank 8)
- How do I remove duplicate rows? (rank 13)
- [How do I compute several aggregates at once with named outputs?](../25-compute-aggregates-once-named-outputs/page.md) (rank 25)
