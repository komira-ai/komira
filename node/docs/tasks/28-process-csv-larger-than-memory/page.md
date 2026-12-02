# How do I process a CSV that does not fit in memory?

Read the file in the query and put the filter and the aggregate there too, so that only the small answer reaches JavaScript; `new Session({ memoryLimit })` caps what a query may hold. Memory use on a file larger than memory was not measured here.

<!-- include example.ts -->
```typescript
import { writeFileSync } from "node:fs";

import { Session, type Result } from "@komira-ai/komira";

// A stand-in for a big file: 5000 sales rows, id,city,amount.
const cities = ["Oslo", "Lima", "Pune"];
let text = "id,city,amount\n";
for (let i = 1; i <= 5000; i++) {
  text += `${i},${cities[i % 3]},${i % 50}\n`;
}
writeFileSync("sales.csv", text);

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

// memoryLimit caps the bytes the operators of one query may hold.
const s = new Session({ memoryLimit: 256 * 1024 * 1024 });

// Every query reads the file: the filter and the group-by run in the
// engine, and only the small answer comes back.
await print(await s.sql(
  "SELECT city, count(*) AS n, sum(amount) AS total FROM read_csv('sales.csv')" +
    " WHERE amount >= 10 GROUP BY city ORDER BY city",
));

// The answer's batches are handed over one at a time with for await.
const big = await s.sql("SELECT id, amount FROM read_csv('sales.csv') WHERE amount >= 40");
let rowsSeen = 0;
let amountSum = 0;
for await (const batch of big) {
  rowsSeen += batch.numRows;
  for (const row of batch) {
    const v: unknown = row["amount"];
    amountSum += Number(v);
  }
}
console.log(rowsSeen, amountSum);

s.close();
```

Output:

<!-- include expected_output.txt -->
```text
city	n	total
Lima	1334	39353
Oslo	1333	39330
Pune	1333	39317
1000 44500
```

## Notes

- It needs Node.js 22.18 or later, which runs a `.ts` file as it is written (`node example.ts`), and the package `@komira-ai/komira` with its peer `apache-arrow`.
- The CSV file is read in the query, with `read_csv('sales.csv')`, where the Python example registers it with `register_csv`: the package's `registerCsv` checks its arguments and then rejects with `UnsupportedOperation` today. It is not loaded: every query reads it again.
- `memoryLimit` is the bytes the operators of one query may hold in total: a query that needs more is refused at the execute step with the code `MEMORY_BUDGET_EXCEEDED` instead of exhausting the machine.
- A `Result` is read once, with `toArrow()` or with `for await`, which hands over its record batches one at a time.
- What this page does not show: working through the file in pieces, as pandas' `read_csv(path, chunksize=n)` does, which has no form in komira yet (komira-ai/komira#2369). And `sql()` resolves once the engine has run the whole query, holding the answer's batches in native memory, so `for await` reads batches that are all already made: a big answer is held whole until it is read. Keep the answer small in the query, as the first query does.
- `toArrow()` gives an `apache-arrow` `Table`. An integer column of the CSV is a 64-bit integer, which a row gives as a `bigint`; `String` writes it without the `n`. `sum(amount)` of an integer column prints as its digits; `Number(v)` turns each `bigint` amount into a number to add up.
- The example writes a 5000-row file so that it runs in the check; the same code is what you would write for a larger file.

## Related

- [How do I read a CSV file?](../1-read-csv-file/page.md) (rank 1)
- [How do I group by a column and sum another column?](../4-group-by-column-and-sum/page.md) (rank 4)
- [How do I write a table to a CSV file?](../11-write-table-csv-file/page.md) (rank 11)
- [How do I turn a query result into pandas, polars or Arrow?](../33-turn-query-result-pandas-polars-arrow/page.md) (rank 33)
