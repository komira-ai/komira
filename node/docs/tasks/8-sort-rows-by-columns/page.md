# How do I sort rows by one or more columns?

Name the keys in `ORDER BY`, each with `DESC` where it should run downwards: `ORDER BY team, score DESC` sorts by team, then by score from high to low within each team.

<!-- include example.ts -->
```typescript
import { writeFileSync } from "node:fs";

import { Session, type Result } from "@komira-ai/komira";

// Cy has no score: the empty field reads as NULL.
writeFileSync("scores.csv", "name,team,score\nAna,red,9\nBo,blue,7\nCy,red,\nDi,blue,9\nEd,red,7\nFlo,blue,5\n");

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

// ORDER BY lists the keys, each with its own direction. A NULL sorts last
// in both directions unless the key says NULLS FIRST.
await print(await s.sql(
  "SELECT name, team, score FROM read_csv('scores.csv')" +
    " ORDER BY team, score DESC",
));

// NULLS FIRST moves the NULL score to the front; name breaks the tie
// between rows with the same score.
await print(await s.sql(
  "SELECT name, score FROM read_csv('scores.csv')" +
    " ORDER BY score DESC NULLS FIRST, name",
));

// Directions mix freely: team downwards, then score upwards, then name.
await print(await s.sql(
  "SELECT name, team, score FROM read_csv('scores.csv')" +
    " ORDER BY team DESC, score, name",
));

s.close();
```

Output:

<!-- include expected_output.txt -->
```text
name	team	score
Di	blue	9
Bo	blue	7
Flo	blue	5
Ana	red	9
Ed	red	7
Cy	red	NULL
name	score
Cy	NULL
Ana	9
Di	9
Bo	7
Ed	7
Flo	5
name	team	score
Ed	red	7
Ana	red	9
Cy	red	NULL
Flo	blue	5
Bo	blue	7
Di	blue	9
```

## Notes

- It needs Node.js 22.18 or later, which runs a `.ts` file as it is written (`node example.ts`), and the package `@komira-ai/komira` with its peer `apache-arrow`.
- The CSV file is read in the query, with `read_csv('scores.csv')`, where the Python example registers it with `register_csv`: the package's `registerCsv` checks its arguments and then rejects with `UnsupportedOperation` today.
- Every key has its own direction: `ORDER BY team, score DESC` sorts team upwards and score downwards, and `ORDER BY team DESC, score, name` mixes the two the other way round.
- A `NULL` sorts last in both directions. `NULLS FIRST` on a key moves the NULLs of that key to the front, as the second query does for score.
- Rows that tie on every key come out in no promised order. Add a column that breaks the ties, as `name` is added in the second and third queries.
- `toArrow()` gives an `apache-arrow` `Table`. The score column is a 64-bit integer, which a row gives as a `bigint`; `String` writes it without the `n`, and a missing value is `null`, which `print` writes as `NULL`.
- The pandas-shaped `sort_values` and polars-shaped `sort` calls of the Python example have no TypeScript counterpart; `ORDER BY` is the way to sort here.

## Related

- [How do I look at the first rows, row count and columns of a dataset?](../5-look-at-first-rows-and-columns/page.md) (rank 5)
- [How do I take the first or last N rows?](../65-take-first-last-n-rows/page.md) (rank 65)
- How do I get the top N rows per group? (rank 47)
- [How do I rank rows within a group?](../49-rank-rows-within-group/page.md) (rank 49)
