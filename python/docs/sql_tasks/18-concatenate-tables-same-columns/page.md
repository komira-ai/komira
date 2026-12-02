# How do I concatenate (stack) tables with the same columns?

Use `UNION ALL`: it puts the rows of one `SELECT` after the rows of the other.

<!-- include example.sql -->
```sql
-- The two input files, made by COPY over a query of literal rows. Both have
-- the same columns. NULLIF(0, 0) is an integer NULL, which COPY writes as an
-- empty field and read_csv reads back as NULL.
COPY (
  SELECT 1 AS id, 'Ana' AS name, 9 AS amt
  UNION ALL SELECT 2, 'Bo', 7
) TO 'jan.csv' (FORMAT csv, HEADER true);

COPY (
  SELECT 3 AS id, 'Cy' AS name, 4 AS amt
  UNION ALL SELECT 4, 'Di', NULLIF(0, 0)
) TO 'feb.csv' (FORMAT csv, HEADER true);

-- UNION ALL stacks the rows of one query after the rows of the other. The
-- columns match by position, so each SELECT lists them in the same order.
SELECT id, name, amt FROM read_csv('jan.csv')
UNION ALL
SELECT id, name, amt FROM read_csv('feb.csv')
ORDER BY id;

-- Tag each row with the table it came from.
SELECT 'jan' AS month, id, name, amt FROM read_csv('jan.csv')
UNION ALL
SELECT 'feb', id, name, amt FROM read_csv('feb.csv')
ORDER BY id;

-- UNION ALL keeps every row, UNION drops the rows that repeat. Here a file
-- is stacked on itself.
SELECT count(*) AS union_all_rows
FROM (
  SELECT id, name, amt FROM read_csv('jan.csv')
  UNION ALL
  SELECT id, name, amt FROM read_csv('jan.csv')
) AS t;

SELECT count(*) AS union_rows
FROM (
  SELECT id, name, amt FROM read_csv('jan.csv')
  UNION
  SELECT id, name, amt FROM read_csv('jan.csv')
) AS t;
```

Output:

<!-- include expected_output.txt -->
```text
Count
2
Count
2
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

- The input files are made in the example itself: each `COPY (<query of literal rows>) TO '<file>' (FORMAT csv, HEADER true)` writes one file and answers one column, `Count`, with the number of rows it wrote (2 each).
- `UNION ALL` keeps every row; `UNION` (the same as `UNION DISTINCT`) drops the rows that repeat, as the two counts show: 4 rows with `UNION ALL` and 2 with `UNION` when a file is stacked on itself. `INTERSECT` and `EXCEPT` work too; `INTERSECT ALL` and `EXCEPT ALL` are refused by name.
- The columns of a set operation match by position, not by name, so put the column list in the same order in every `SELECT`. DuckDB's `UNION ALL BY NAME` is not supported today.
- A literal beside the columns, such as `'jan' AS month`, tags each row with the table it came from; the later `SELECT`s of the chain need only the literal, since the column names come from the first.
- A missing value is written `NULLIF(0, 0)`, an integer NULL, which `COPY` writes as an empty field and `read_csv` reads back as NULL; the stack keeps it and the example prints it as `NULL`.
- `ORDER BY` after the last `SELECT` sorts the whole stack. Rows come back in no promised order unless the query sorts them, so every query that returns more than one row ends in `ORDER BY`.
- Every value the example prints is an integer or a string, so the Python lines and the TypeScript lines print the same bytes.

## Related

- [How do I read many files matching a pattern into one table?](../19-read-many-files-matching-pattern-table/page.md) (rank 19)
- [How do I remove duplicate rows?](../13-remove-duplicate-rows/page.md) (rank 13)
- [How do I rename columns?](../16-rename-columns/page.md) (rank 16)
- [How do I join two tables on a key?](../10-join-two-tables-on-key/page.md) (rank 10)
