# How do I join where a value falls between two bounds?

Put the range in the join's `ON`: `JOIN read_csv('bands.csv') AS b ON r.reading BETWEEN b.lo AND b.hi` pairs each row with the row whose bounds contain its value.

<!-- include example.sql -->
```sql
-- The two input files, made by COPY over a query of literal rows.
COPY (
  SELECT 1 AS id, 5 AS reading
  UNION ALL SELECT 2, 10
  UNION ALL SELECT 3, 19
  UNION ALL SELECT 4, 25
  UNION ALL SELECT 5, 40
) TO 'readings.csv' (FORMAT csv, HEADER true);

COPY (
  SELECT 'low' AS band, 0 AS lo, 9 AS hi
  UNION ALL SELECT 'mid', 10, 19
  UNION ALL SELECT 'high', 20, 29
) TO 'bands.csv' (FORMAT csv, HEADER true);

-- A range join: ON takes a condition between the two tables, not only
-- an equality. BETWEEN includes both bounds. read_csv reads each file in
-- the query itself.
SELECT r.id AS id, r.reading AS reading, b.band AS band
FROM read_csv('readings.csv') AS r JOIN read_csv('bands.csv') AS b
  ON r.reading BETWEEN b.lo AND b.hi
ORDER BY r.id;

-- The same join with two comparisons: here the upper bound is excluded.
SELECT r.id AS id, b.band AS band
FROM read_csv('readings.csv') AS r JOIN read_csv('bands.csv') AS b
  ON r.reading >= b.lo AND r.reading < b.hi
ORDER BY r.id;
```

Output:

<!-- include expected_output.txt -->
```text
Count
5
Count
3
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

To run the statements:

1. Save them as `example.sql` in an empty folder.
2. Python: run `pip install komira`, save the lines below as `run_sql.py` in that folder, and run `python run_sql.py` there.
3. TypeScript, on Node.js 22.18 or later: in that folder run `npm init -y`, then `npm pkg set type=module` (the lines use top-level `await`, which needs an ES module), then `npm install @komira-ai/komira apache-arrow`; save the lines below as `run_sql.ts`, and run `node run_sql.ts` there.

<!-- include run_sql.py -->
```python
import komira

with komira.Session() as s:
    for statement in filter(str.strip, open("example.sql").read().split(";\n")):
        table = s.sql(statement).to_arrow()
        print("\t".join(table.column_names))
        for row in table.to_pylist():
            print("\t".join("NULL" if v is None else str(v) for v in row.values()))
```

<!-- include run_sql.ts -->
```typescript
import { readFileSync } from "node:fs";
import { Session } from "@komira-ai/komira";

const s = new Session();
for (const statement of readFileSync("example.sql", "utf8").split(";\n").filter((q) => q.trim())) {
  const table = await (await s.sql(statement)).toArrow();
  const names = table.schema.fields.map((f) => f.name);
  console.log(names.join("\t"));
  for (const row of table) {
    console.log(names.map((n) => { const v: unknown = row[n]; return v == null ? "NULL" : String(v); }).join("\t"));
  }
}
s.close();
```

## Notes

- The two input files are made in the example itself: each `COPY (<query of literal rows>) TO '<file>.csv' (FORMAT csv, HEADER true)` writes one file and answers one column, `Count`, with the number of rows it wrote (5 and 3). The row order in a CSV file does not matter here, because both joins end in `ORDER BY`.
- The CSV files are read in the query, with `read_csv('<file>')`.
- Every value the example prints is an integer or a string, so the Python lines and the TypeScript lines print the same bytes.
- `BETWEEN lo AND hi` keeps both ends, so reading 19 matches the `mid` band (10 to 19). Write the two comparisons to exclude an end, as the second query does.
- A reading that falls in no band (id 5) has no match, so an inner join drops it. If bands overlap, a reading matches every band that contains it and appears once for each.
- An inner `JOIN ... ON` with a range is bound as a cross join filtered by the condition, so it compares every reading with every band: fine for a small lookup table such as bands, slow when both sides are large.
- A `LEFT`, `RIGHT` or `FULL` join whose `ON` has no equality (`ON r.reading BETWEEN b.lo AND b.hi`) is refused by name today. Add an equality on a shared key if there is one, or use the inner join.

## Related

- [How do I cross join two tables?](../71-cross-join-two-tables/page.md) (rank 71)
- How do I match each row to the nearest earlier timestamp (as-of join)? (rank 72, gap; no page yet)
- [How do I join on multiple columns?](../73-join-multiple-columns/page.md) (rank 73)
- [How do I join many tables in one query?](../74-join-many-tables-query/page.md) (rank 74)
