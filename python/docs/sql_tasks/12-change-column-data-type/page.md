# How do I change a column's data type?

Cast it: `CAST(col AS type)` or `col::type`, to `INTEGER`, `BIGINT`, `REAL`, `DOUBLE` or, from an integer, `VARCHAR`. Text to a number is not served yet.

<!-- include example.sql -->
```sql
-- The input file, made by COPY over a query of literal rows. Every value
-- is a whole number: tenths is a length in tenths of a metre.
COPY (
  SELECT 1 AS id, 25 AS tenths, 3 AS qty
  UNION ALL SELECT 2, 35, 4
  UNION ALL SELECT 3, 100, 5
) TO 'items.csv' (FORMAT csv, HEADER true);

-- CAST(x AS type) and x::type change a column's type. An integer goes to
-- text with VARCHAR and to another integer width with INTEGER or BIGINT.
SELECT CAST(id AS VARCHAR) AS id_text, qty::BIGINT AS qty_big, CAST(qty AS INTEGER) AS qty_int
FROM read_csv('items.csv')
ORDER BY id;

-- A number goes through DOUBLE and back to BIGINT: the cast to BIGINT
-- rounds a half to the even integer, so 2.5 gives 2 and 3.5 gives 4.
SELECT id, CAST(CAST(tenths AS DOUBLE) / 10 AS BIGINT) AS metres
FROM read_csv('items.csv')
ORDER BY id;
```

Output:

<!-- include expected_output.txt -->
```text
Count
3
id_text	qty_big	qty_int
1	3	3
2	4	4
3	5	5
id	metres
1	2
2	4
3	10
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

- This form is partial: it changes a number's type, and not text into a number. `CAST` from a string to `BIGINT` is refused by name today (`probe_text_to_number.sql` holds the refusal); the engine does not yet round a fractional text the way DuckDB does, so it refuses every string operand rather than answer differently. Cast a numeric column, or convert the text before the statements run.
- The input file is made in the example itself: `COPY (<query of literal rows>) TO 'items.csv' (FORMAT csv, HEADER true)` writes one file and answers one column, `Count`, with the number of rows it wrote (3).
- `CAST(x AS type)` and `x::type` are the same cast. `INTEGER`, `BIGINT`, `REAL` and `DOUBLE` are served as targets, and `VARCHAR` from an integer or a string operand. `CAST(<float or decimal> AS VARCHAR)` is refused by name today.
- A cast from a float to an integer rounds half to even, as DuckDB does: 2.5 gives 2 and 3.5 gives 4. Check a float column before casting it down.
- Every value the example prints is an integer or a string, so the Python lines and the TypeScript lines print the same bytes. A `DOUBLE` column would print as `3.0` in Python and `3` in JavaScript, so the example casts back to `BIGINT` before it prints.
- Rows come back in no promised order unless the query sorts them, so every query that returns more than one row ends in `ORDER BY`.

## Related

- [How do I parse strings into dates?](../23-parse-strings-dates/page.md) (rank 23)
- [How do I rename columns?](../16-rename-columns/page.md) (rank 16)
- [How do I select or drop columns?](../34-select-drop-columns/page.md) (rank 34)
- [How do I apply a function to every value in a column?](../17-apply-function-value-column/page.md) (rank 17)
