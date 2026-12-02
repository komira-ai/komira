# How do I join where a value falls between two bounds?

Put the range in the join's `ON`: `JOIN read_csv('bands.csv') AS b ON r.reading BETWEEN b.lo AND b.hi` pairs each row with the row whose bounds contain its value.

<!-- include example.ts -->
```typescript
import { writeFileSync } from "node:fs";

import { Session, type Result } from "@komira-ai/komira";

writeFileSync("readings.csv", "id,reading\n1,5\n2,10\n3,19\n4,25\n5,40\n");
writeFileSync("bands.csv", "band,lo,hi\nlow,0,9\nmid,10,19\nhigh,20,29\n");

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

// A range join: ON takes a condition between the two tables, not only
// an equality. BETWEEN includes both bounds. read_csv reads each file in
// the query itself.
await print(await s.sql(
  "SELECT r.id AS id, r.reading AS reading, b.band AS band" +
    " FROM read_csv('readings.csv') AS r JOIN read_csv('bands.csv') AS b" +
    " ON r.reading BETWEEN b.lo AND b.hi ORDER BY r.id",
));

// The same join with two comparisons: here the upper bound is excluded.
await print(await s.sql(
  "SELECT r.id AS id, b.band AS band" +
    " FROM read_csv('readings.csv') AS r JOIN read_csv('bands.csv') AS b" +
    " ON r.reading >= b.lo AND r.reading < b.hi ORDER BY r.id",
));

s.close();
```

Output:

<!-- include expected_output.txt -->
```text
id	reading	band
1	5	low
2	10	mid
3	19	mid
4	25	high
id	band
1	low
2	mid
4	high
```

## Notes

- It needs Node.js 22.18 or later, which runs a `.ts` file as it is written (`node example.ts`), and the package `@komira-ai/komira` with its peer `apache-arrow`.
- The CSV files are read in the query, with `read_csv('<file>')`, where the Python example registers them with `register_csv`: the package's `registerCsv` checks its arguments and then rejects with `UnsupportedOperation` today.
- `BETWEEN lo AND hi` keeps both ends, so reading 19 matches the `mid` band (10 to 19). Write the two comparisons to exclude an end, as the second query does.
- A reading that falls in no band (id 5) has no match, so an inner join drops it. If bands overlap, a reading matches every band that contains it and appears once for each.
- An inner `JOIN ... ON` with a range is bound as a cross join filtered by the condition, so it compares every reading with every band: fine for a small lookup table such as bands, slow when both sides are large.
- A `LEFT`, `RIGHT` or `FULL` join whose `ON` has no equality (`ON r.reading BETWEEN b.lo AND b.hi`) is refused by name today. Add an equality on a shared key if there is one, or use the inner join.
- `toArrow()` gives an `apache-arrow` `Table`. An integer column of the CSV is a 64-bit integer, which a row gives as a `bigint`; `String` writes it without the `n`.

## Related

- [How do I cross join two tables?](../71-cross-join-two-tables/page.md) (rank 71)
- How do I match each row to the nearest earlier timestamp (as-of join)? (rank 72, gap; no page yet)
- [How do I join on multiple columns?](../73-join-multiple-columns/page.md) (rank 73)
- [How do I join many tables in one query?](../74-join-many-tables-query/page.md) (rank 74)
