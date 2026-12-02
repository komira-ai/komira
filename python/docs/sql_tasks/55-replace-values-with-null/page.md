# How do I replace specific values such as 'N/A' with null?

`NULLIF(score, -1)` turns one placeholder into NULL, and `CASE WHEN score IN (-1, -99) THEN NULL ELSE score END` turns several. Only a numeric column can be cleaned in SQL today: `NULLIF` over a text column is refused.

<!-- include example.sql -->
```sql
-- The input file, made by COPY over a query of literal rows: -1 and -99 are
-- placeholders for a missing score, and N/A, n/a and - for a missing text.
COPY (
  SELECT 'Ana' AS name, 'Oslo' AS city, '555-0101' AS phone, 8 AS score
  UNION ALL SELECT 'Bo', 'N/A', 'n/a', -1
  UNION ALL SELECT 'Cy', 'Lima', '555-0103', 6
  UNION ALL SELECT 'Di', 'N/A', '-', -99
) TO 'contacts.csv' (FORMAT csv, HEADER true);

-- NULLIF(value, placeholder) is NULL where the value equals the placeholder.
SELECT name, NULLIF(score, -1) AS score
FROM read_csv('contacts.csv')
ORDER BY name;

-- Several placeholders at once: CASE WHEN ... IN (...) THEN NULL.
SELECT name, CASE WHEN score IN (-1, -99) THEN NULL ELSE score END AS score
FROM read_csv('contacts.csv')
ORDER BY name;

-- The NULLs are real: count, min and sum skip them, where min over the
-- placeholders finds -99.
SELECT count(*) AS n_rows,
  count(CASE WHEN score IN (-1, -99) THEN NULL ELSE score END) AS n_scores,
  min(score) AS min_raw,
  min(CASE WHEN score IN (-1, -99) THEN NULL ELSE score END) AS min_score,
  sum(CASE WHEN score IN (-1, -99) THEN NULL ELSE score END) AS total
FROM read_csv('contacts.csv');
```

Output:

<!-- include expected_output.txt -->
```text
Count
4
name	score
Ana	8
Bo	NULL
Cy	6
Di	-99
name	score
Ana	8
Bo	NULL
Cy	6
Di	NULL
n_rows	n_scores	min_raw	min_score	total
4	2	-99	6	14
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

- The input file is made in the example itself: `COPY (<query of literal rows>) TO 'contacts.csv' (FORMAT csv, HEADER true)` writes it and answers one column, `Count`, with the number of rows it wrote (4).
- `NULLIF(score, -1)` is NULL where `score` equals -1 and `score` elsewhere. For several placeholders, `CASE WHEN score IN (-1, -99) THEN NULL ELSE score END` takes the whole list. Matching is exact.
- After the replacement the values are real NULLs: `count`, `min` and `sum` skip them. Over the raw column, `min` finds the placeholder -99.
- This form is partial: the text columns keep their placeholders. `NULLIF(city, 'N/A')` over a text column is refused by name today, and so is `read_csv`'s `nullstr` option, which would read a placeholder as NULL (komira-ai/komira#2401). `probe_nullif_text.sql` and `probe_read_nullstr.sql` beside this page try them, and each must fail with the line in its `.error.txt`. The day one runs, this page's check goes red, and the page and the catalogue status change with it.
- `count()` and `min()` of an integer column are `BIGINT`, and `sum()` of one is a `DECIMAL(38, 0)`; the Python lines and the TypeScript lines print both as their digits.

## Related

- [How do I find and fill missing values?](../6-find-fill-missing-values/page.md) (rank 6)
- [How do I drop rows with missing values?](../7-drop-rows-missing-values/page.md) (rank 7)
- [How do I add a column with if/else (case when) logic?](../30-add-column-if-else-logic/page.md) (rank 30)
- How do I convert a column to numbers, turning bad values into null? (rank 60)
