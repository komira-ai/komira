# How do I turn a query result into pandas, polars or Arrow?

`await (await s.sql(query)).toArrow()` gives an `apache-arrow` `Table`, and `for await` over a `Result` gives its record batches. pandas and polars are Python libraries; in JavaScript the answer is Arrow.

<!-- include example.ts -->
```typescript
import { writeFileSync } from "node:fs";

import { KomiraError, Session } from "@komira-ai/komira";

writeFileSync(
  "orders.csv",
  "order_id,customer,region,amount\n1,Ana,east,120\n2,Bo,west,80\n3,Ana,east,45\n4,Cy,north,200\n5,Bo,west,150\n",
);

const QUERY = "SELECT order_id, customer, amount FROM read_csv('orders.csv') WHERE amount > 100 ORDER BY order_id";

const s = new Session();

// A query's answer is a Result, and toArrow() reads it as an apache-arrow Table.
const table = await (await s.sql(QUERY)).toArrow();
const names = table.schema.fields.map((f) => f.name);
console.log(table.numRows, names.join(","));

// A row at a time: each row is an object keyed by column name.
for (const row of table) {
  console.log(names.map((n) => { const v: unknown = row[n]; return v == null ? "NULL" : String(v); }).join("\t"));
}

// A column at a time: getChild gives an Arrow Vector, toArray() its values.
for (const n of names) {
  const column = table.getChild(n);
  console.log(n, column === null ? "" : Array.from(column.toArray(), String).join(","));
}

// A Result is read once: reading it again says so.
const result = await s.sql(QUERY);
await result.toArrow();
try {
  await result.toArrow();
} catch (e) {
  if (!(e instanceof KomiraError)) throw e;
  console.log(e.message);
}

// for await hands over a Result's record batches, one at a time.
let rows = 0;
for await (const batch of await s.sql(QUERY)) {
  rows += batch.numRows;
}
console.log(rows);

s.close();
```

Output:

<!-- include expected_output.txt -->
```text
3 order_id,customer,amount
1	Ana	120
4	Cy	200
5	Bo	150
order_id 1,4,5
customer Ana,Cy,Bo
amount 120,200,150
the result was already read
3
```

## Notes

- It needs Node.js 22.18 or later, which runs a `.ts` file as it is written (`node example.ts`), and the package `@komira-ai/komira` with its peer `apache-arrow`.
- The CSV file is read in the query, with `read_csv('orders.csv')`, where the Python example registers it with `register_csv`: the package's `registerCsv` checks its arguments and then rejects with `UnsupportedOperation` today.
- `toArrow()` gives a `Table` of the `apache-arrow` you installed beside the package: `numRows`, `schema.fields` for the column names, iteration for the rows (each an object keyed by column name), and `getChild(name)` for a column as an Arrow `Vector`, whose `toArray()` gives its values.
- `for await (const batch of result)` hands over the result's record batches in order, each an `apache-arrow` `RecordBatch`; leaving the loop early releases the batches not read.
- A `Result` is read once, by whichever of `toArrow()` or `for await` comes first; a second read rejects with `KomiraError` and the message `the result was already read`. Run the query again to read it again.
- An integer column of the CSV is a 64-bit integer: a row gives it as a `bigint`, and `toArray()` as a `BigInt64Array`. `String` writes each without the `n`.
- Rows come back in no promised order unless the query sorts them, so the query ends in `ORDER BY order_id`.

## Related

- [How do I read a CSV file?](../1-read-csv-file/page.md) (rank 1)
- [How do I select columns and filter rows?](../2-select-columns-filter-rows/page.md) (rank 2)
- [How do I process a CSV that does not fit in memory?](../28-process-csv-larger-than-memory/page.md) (rank 28)
- How do I write a table to Parquet? (rank 27)
