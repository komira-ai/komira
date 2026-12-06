# How do I validate data: nulls, uniqueness, ranges?

Write each rule as a SQL query that counts the rows breaking it, run them one by one, then list the rows that break them.

<!-- include example.ts -->
```typescript
import { writeFileSync } from "node:fs";

import { Session, type Result } from "@komira-ai/komira";

// A missing age, a missing name, an id used twice, ages outside 0..120, and
// one at 120. An empty field reads as NULL.
writeFileSync(
  "people.csv",
  "id,name,age\n1,Ana,34\n2,Bo,\n3,Cy,29\n3,Di,150\n5,,41\n6,Ed,-2\n7,Flo,120\n",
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

// One query per rule; each counts the rows that break it, and 0 means the
// rule holds.
const checks: [string, string][] = [
  ["id is null", "SELECT count(*) AS bad FROM read_csv('people.csv') WHERE id IS NULL"],
  ["name is null", "SELECT count(*) AS bad FROM read_csv('people.csv') WHERE name IS NULL"],
  ["age is null", "SELECT count(*) AS bad FROM read_csv('people.csv') WHERE age IS NULL"],
  [
    "age outside 0..120",
    "SELECT count(*) AS bad FROM read_csv('people.csv') WHERE age < 0 OR age > 120",
  ],
  [
    "id repeated",
    "SELECT count(*) AS bad FROM" +
      " (SELECT id FROM read_csv('people.csv') GROUP BY id HAVING count(*) > 1) AS d",
  ],
];

const s = new Session();

// count(*) is a 64-bit integer, which a row gives as a bigint.
for (const [rule, sql] of checks) {
  const table = await (await s.sql(sql)).toArrow();
  const bad: unknown = table.get(0)?.["bad"];
  console.log(`${bad === 0n ? "ok  " : "FAIL"} ${rule}: ${String(bad)}`);
}

// The rows that break the null and range rules, not just their count.
await print(await s.sql(
  "SELECT id, name, age FROM read_csv('people.csv')" +
    " WHERE name IS NULL OR age IS NULL OR age < 0 OR age > 120 ORDER BY id, name",
));

// The rows whose id is used more than once, from a window count.
await print(await s.sql(
  "SELECT id, name, age FROM" +
    " (SELECT id, name, age, count(*) OVER (PARTITION BY id) AS n FROM read_csv('people.csv')) AS counted" +
    " WHERE n > 1 ORDER BY id, name",
));

s.close();
```

Output:

<!-- include expected_output.txt -->
```text
ok   id is null: 0
FAIL name is null: 1
FAIL age is null: 1
FAIL age outside 0..120: 2
FAIL id repeated: 1
id	name	age
2	Bo	NULL
3	Di	150
5	NULL	41
6	Ed	-2
id	name	age
3	Cy	29
3	Di	150
```

## Notes

- It needs Node.js 22.18 or later, which runs a `.ts` file as it is written (`node example.ts`), and the package `@komira-ai/komira` with its peer `apache-arrow`.
- The CSV file is read in the query, with `read_csv('people.csv')`, where the Python example registers it with `register_csv`: the package's `registerCsv` checks its arguments and then rejects with `UnsupportedOperation` today.
- Each check is a plain `count(*)` with a `WHERE` (nulls, ranges) or a `GROUP BY ... HAVING count(*) > 1` (uniqueness); a count of 0 means the rule holds. `count(*)` is a 64-bit integer, which a row gives as a `bigint`, so the example compares it with `0n`; `table.get(0)` is the result's first row.
- `id is null` holds, so it prints `ok`. A comparison such as `age < 0` is never true for a NULL age, so row 2 is counted by `age is null` alone. The range is inclusive: row 7, aged 120, breaks no rule. An empty cell of the file reads as NULL, as the name of row 5 and the age of row 2 do.
- The id 3 appears twice, so `id repeated` counts one id; the last query lists both of its rows, from a window count over the id.
- To stop a pipeline on a failure, throw when a count is not `0n`, or set `process.exitCode` when any rule prints `FAIL`.
- Rows come back in no promised order unless the query sorts them, so every query ends in `ORDER BY`.

## Related

- [How do I find (not drop) duplicate rows?](../57-find-duplicate-rows/page.md) (rank 57)
- [How do I find and fill missing values?](../6-find-fill-missing-values/page.md) (rank 6)
- How do I convert a column to numbers, turning bad values into null? (rank 60)
- [How do I detect outliers?](../56-detect-outliers/page.md) (rank 56)
