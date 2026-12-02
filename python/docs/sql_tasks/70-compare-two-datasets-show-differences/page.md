# How do I compare two datasets and show the differences?

`FULL JOIN` the two versions on their key and keep the rows with no partner or with different values; `EXCEPT` lists the whole rows of one version that the other does not hold.

<!-- include example.sql -->
```sql
-- Two versions of a small stock table, keyed by id, made by COPY over a
-- query of literal rows. Row 5's old qty is missing: NULLIF(0, 0) is an
-- integer NULL, which COPY writes as an empty field and read_csv reads back
-- as NULL.
COPY (
  SELECT 1 AS id, 10 AS qty
  UNION ALL SELECT 2, 5
  UNION ALL SELECT 3, 7
  UNION ALL SELECT 5, NULLIF(0, 0)
) TO 'stock_old.csv' (FORMAT csv, HEADER true);

COPY (
  SELECT 2 AS id, 5 AS qty
  UNION ALL SELECT 3, 9
  UNION ALL SELECT 4, 3
  UNION ALL SELECT 5, 4
) TO 'stock_new.csv' (FORMAT csv, HEADER true);

-- A FULL JOIN on the key lines the versions up. A row with no partner was
-- removed or added; a row whose two values differ changed. The last two
-- tests catch a NULL against a number, which <> does not.
SELECT coalesce(o.id, n.id) AS key_id,
  CASE WHEN n.id IS NULL THEN 'removed'
    WHEN o.id IS NULL THEN 'added' ELSE 'changed' END AS kind,
  o.qty AS old_qty, n.qty AS new_qty
FROM read_csv('stock_old.csv') AS o FULL JOIN read_csv('stock_new.csv') AS n
  ON o.id = n.id
WHERE o.id IS NULL OR n.id IS NULL OR o.qty <> n.qty
  OR (o.qty IS NULL AND n.qty IS NOT NULL)
  OR (o.qty IS NOT NULL AND n.qty IS NULL)
ORDER BY key_id;

-- o.qty <> n.qty alone is NULL, not true, when one side is NULL: it finds
-- row 3 and misses row 5.
SELECT o.id AS id
FROM read_csv('stock_old.csv') AS o JOIN read_csv('stock_new.csv') AS n
  ON o.id = n.id
WHERE o.qty <> n.qty
ORDER BY id;

-- EXCEPT compares whole rows: the rows of one version that the other does
-- not hold.
SELECT id, qty FROM read_csv('stock_old.csv')
EXCEPT SELECT id, qty FROM read_csv('stock_new.csv')
ORDER BY id;

SELECT id, qty FROM read_csv('stock_new.csv')
EXCEPT SELECT id, qty FROM read_csv('stock_old.csv')
ORDER BY id;
```

Output:

<!-- include expected_output.txt -->
```text
Count
4
Count
4
key_id	kind	old_qty	new_qty
1	removed	10	NULL
3	changed	7	9
4	added	NULL	3
5	changed	NULL	4
id
3
id	qty
1	10
3	7
5	NULL
id	qty
3	9
4	3
5	4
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

- The two input files are made in the example itself: each `COPY (<query of literal rows>) TO '<file>.csv' (FORMAT csv, HEADER true)` writes one file and answers one column, `Count`, with the number of rows it wrote (4 and 4). The files are read in the query, with `read_csv('<file>')`.
- `coalesce` takes the key from whichever side has it, and `CASE` names the kind of difference. Row 2 is the same in both versions, so no query prints it.
- `o.qty <> n.qty` is NULL, not true, when either value is NULL, so on its own it misses row 5, whose old qty is missing (the second query). The first query adds two tests that catch a NULL on one side only. `IS DISTINCT FROM` says the same in two words in DuckDB, and is refused by name today (komira-ai/komira#1218).
- `EXCEPT` compares whole rows and returns distinct rows; `EXCEPT ALL` is refused (komira-ai/komira#1229). A row that changed is in both directions, with its old value and its new one: row 3, and row 5, whose (5, NULL) is not (5, 4).
- Rows come back in no promised order unless the query sorts them, so every query ends in `ORDER BY`.
- Every value the example prints is an integer, a string or NULL, so the Python lines and the TypeScript lines print the same bytes.

## Related

- [How do I find rows in A that are not in B (anti-join)?](../69-anti-join-rows-in-a-not-in-b/page.md) (rank 69)
- [How do I join two tables on a key?](../10-join-two-tables-on-key/page.md) (rank 10)
- [How do I left join and keep unmatched rows?](../36-left-join-keep-unmatched-rows/page.md) (rank 36)
- [How do I join on multiple columns?](../73-join-multiple-columns/page.md) (rank 73)
