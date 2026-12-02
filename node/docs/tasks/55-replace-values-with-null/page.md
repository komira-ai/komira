# How do I replace specific values such as 'N/A' with null?

In the SQL text, `NULLIF(score, -1)` turns one placeholder into NULL, and `CASE WHEN score IN (-1, -99) THEN NULL ELSE score END` turns several. Only a numeric column can be cleaned in SQL today: `NULLIF` over a text column is refused.

<!-- include example.ts -->
```typescript
import { writeFileSync } from "node:fs";

import { Session, type Result } from "@komira-ai/komira";

// -1 and -99 are placeholders for a missing score, and N/A, n/a and - for a
// missing text.
writeFileSync(
  "contacts.csv",
  "name,city,phone,score\nAna,Oslo,555-0101,8\nBo,N/A,n/a,-1\nCy,Lima,555-0103,6\nDi,N/A,-,-99\n",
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

// NULLIF(value, placeholder) is NULL where the value equals the placeholder.
await print(await s.sql(
  "SELECT name, NULLIF(score, -1) AS score FROM read_csv('contacts.csv') ORDER BY name",
));

// Several placeholders at once: CASE WHEN ... IN (...) THEN NULL.
await print(await s.sql(
  "SELECT name, CASE WHEN score IN (-1, -99) THEN NULL ELSE score END AS score" +
    " FROM read_csv('contacts.csv') ORDER BY name",
));

// The NULLs are real: count, min and sum skip them, where min over the
// placeholders finds -99.
const clean = "CASE WHEN score IN (-1, -99) THEN NULL ELSE score END";
await print(await s.sql(
  "SELECT count(*) AS n_rows," +
    ` count(${clean}) AS n_scores,` +
    " min(score) AS min_raw," +
    ` min(${clean}) AS min_score,` +
    ` sum(${clean}) AS total` +
    " FROM read_csv('contacts.csv')",
));

s.close();
```

Output:

<!-- include expected_output.txt -->
```text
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

## Notes

- It needs Node.js 22.18 or later, which runs a `.ts` file as it is written (`node example.ts`), and the package `@komira-ai/komira` with its peer `apache-arrow`.
- The CSV file is read in the query, with `read_csv('contacts.csv')`, where the Python example registers it with `register_csv`: the package's `registerCsv` checks its arguments and then rejects with `UnsupportedOperation` today.
- The Python example also replaces the text placeholders with the pandas-shaped `replace` and the polars-shaped `when/then/otherwise`; the TypeScript package has no frame API, and its SQL cannot clean a text column yet, so the example cleans the numeric one.
- `NULLIF(score, -1)` is NULL where `score` equals -1 and `score` elsewhere. For several placeholders, `CASE WHEN score IN (-1, -99) THEN NULL ELSE score END` takes the whole list. Matching is exact.
- After the replacement the values are real NULLs: `count`, `min` and `sum` skip them. Over the raw column, `min` finds the placeholder -99.
- This form is partial: the text columns keep their placeholders. `NULLIF(city, 'N/A')` over a text column is refused by name today, and so is `read_csv`'s `nullstr` option, which would read a placeholder as NULL (komira-ai/komira#2401). `probe_nullif_text.ts` and `probe_read_nullstr.ts` beside this page try them, and each must fail with the line in its `.error.txt`. The day one runs, this page's check goes red, and the page and the catalogue status change with it.
- `toArrow()` gives an `apache-arrow` `Table`. `count()` and `min()` of an integer column are 64-bit integers, which a row gives as a `bigint`, and `String` writes them without the `n`; `sum()` of one is a `DECIMAL(38, 0)`, and `String` writes its value as its digits.

## Related

- [How do I find and fill missing values?](../6-find-fill-missing-values/page.md) (rank 6)
- [How do I drop rows with missing values?](../7-drop-rows-missing-values/page.md) (rank 7)
- [How do I add a column with if/else (case when) logic?](../30-add-column-if-else-logic/page.md) (rank 30)
- How do I convert a column to numbers, turning bad values into null? (rank 60)
