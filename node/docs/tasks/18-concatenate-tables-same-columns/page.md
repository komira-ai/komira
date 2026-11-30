# How do I concatenate (stack) tables with the same columns?

Use `UNION ALL`: it puts the rows of one `SELECT` after the rows of the other.

<!-- include example.ts -->
```typescript
import { writeFileSync } from "node:fs";

import { Session, type Result } from "@komira-ai/komira";

// Two small CSV files with the same columns. An empty field reads as NULL.
writeFileSync("jan.csv", "id,name,amt\n1,Ana,9\n2,Bo,7\n");
writeFileSync("feb.csv", "id,name,amt\n3,Cy,4\n4,Di,\n");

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

// UNION ALL stacks the rows of one query after the rows of the other. The
// columns match by position, so each SELECT lists them in the same order.
await print(await s.sql(
  "SELECT id, name, amt FROM read_csv('jan.csv')" +
    " UNION ALL SELECT id, name, amt FROM read_csv('feb.csv') ORDER BY id",
));

// Tag each row with the table it came from.
await print(await s.sql(
  "SELECT 'jan' AS month, id, name, amt FROM read_csv('jan.csv')" +
    " UNION ALL SELECT 'feb', id, name, amt FROM read_csv('feb.csv') ORDER BY id",
));

// UNION ALL keeps every row, UNION drops the rows that repeat. Here a file
// is stacked on itself.
await print(await s.sql(
  "SELECT count(*) AS union_all_rows FROM (" +
    "SELECT id, name, amt FROM read_csv('jan.csv')" +
    " UNION ALL SELECT id, name, amt FROM read_csv('jan.csv')) AS t",
));
await print(await s.sql(
  "SELECT count(*) AS union_rows FROM (" +
    "SELECT id, name, amt FROM read_csv('jan.csv')" +
    " UNION SELECT id, name, amt FROM read_csv('jan.csv')) AS t",
));

s.close();
```

Output:

<!-- include expected_output.txt -->
```text
id	name	amt
1	Ana	9
2	Bo	7
3	Cy	4
4	Di	NULL
month	id	name	amt
jan	1	Ana	9
jan	2	Bo	7
feb	3	Cy	4
feb	4	Di	NULL
union_all_rows
4
union_rows
2
```

## Notes

- It needs Node.js 22.18 or later, which runs a `.ts` file as it is written (`node example.ts`), and the package `@komira-ai/komira` with its peer `apache-arrow`.
- The CSV files are read in the query, with `read_csv('jan.csv')`, where the Python example registers them with `register_csv`: the package's `registerCsv` checks its arguments and then rejects with `UnsupportedOperation` today. An empty field of a file reads as NULL, and the stack keeps it.
- `UNION ALL` keeps every row; `UNION` (the same as `UNION DISTINCT`) drops the rows that repeat, as the two counts show: 4 rows with `UNION ALL` and 2 with `UNION` when a file is stacked on itself. `INTERSECT` and `EXCEPT` work too; `INTERSECT ALL` and `EXCEPT ALL` are refused by name.
- The columns of a set operation match by position, not by name, so put the column list in the same order in every `SELECT`. DuckDB's `UNION ALL BY NAME` is not supported today.
- A literal beside the columns, such as `'jan' AS month`, tags each row with the table it came from; the later `SELECT`s of the chain need only the literal, since the column names come from the first.
- `toArrow()` gives an `apache-arrow` `Table`. An integer column is a 64-bit integer, which a row gives as a `bigint`; `String` writes it without the `n`.
- `ORDER BY` after the last `SELECT` sorts the whole stack. Rows come back in no promised order unless the query sorts them, so every query that returns more than one row ends in `ORDER BY`.

## Related

- [How do I read many files matching a pattern into one table?](../19-read-many-files-matching-pattern-table/page.md) (rank 19)
- [How do I remove duplicate rows?](../13-remove-duplicate-rows/page.md) (rank 13)
- [How do I rename columns?](../16-rename-columns/page.md) (rank 16)
- [How do I join two tables on a key?](../10-join-two-tables-on-key/page.md) (rank 10)
