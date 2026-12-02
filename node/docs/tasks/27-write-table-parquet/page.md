# How do I write a table to Parquet?

Run `COPY (query) TO 'file.parquet' (FORMAT parquet)` through `s.sql`: it writes the query's rows to one Parquet file and answers how many it wrote.

<!-- include example.ts -->
```typescript
import { writeFileSync } from "node:fs";

import { Session, type Result } from "@komira-ai/komira";

writeFileSync("orders.csv", "order_id,customer,amount\n1,Ana,120\n2,Bo,40\n3,Ana,75\n4,Cy,200\n");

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

// COPY writes a query's rows to one Parquet file and answers how many it
// wrote.
await print(await s.sql(
  "COPY (SELECT order_id, customer, amount FROM read_csv('orders.csv')" +
    " WHERE amount >= 75 ORDER BY order_id)" +
    " TO 'big_orders.parquet' (FORMAT parquet)",
));

// Read the file back to check it: registerParquet names it as a table.
await s.registerParquet("big_orders", "big_orders.parquet");
await print(await s.sql("SELECT * FROM big_orders ORDER BY order_id"));
await print(await s.sql(
  "SELECT customer, sum(amount) AS total FROM big_orders GROUP BY customer ORDER BY customer",
));

// COMPRESSION picks the codec of the file.
await print(await s.sql(
  "COPY (SELECT * FROM big_orders WHERE customer = 'Ana' ORDER BY order_id)" +
    " TO 'ana.parquet' (FORMAT parquet, COMPRESSION zstd)",
));
await print(await s.sql("SELECT * FROM read_parquet('ana.parquet') ORDER BY order_id"));

s.close();
```

Output:

<!-- include expected_output.txt -->
```text
Count
3
order_id	customer	amount
1	Ana	120
3	Ana	75
4	Cy	200
customer	total
Ana	195
Cy	200
Count
2
order_id	customer	amount
1	Ana	120
3	Ana	75
```

## Notes

- It needs Node.js 22.18 or later, which runs a `.ts` file as it is written (`node example.ts`), and the package `@komira-ai/komira` with its peer `apache-arrow`.
- The CSV file is read in the query, with `read_csv('orders.csv')`, where the Python example registers it with `register_csv`: the package's `registerCsv` checks its arguments and then rejects with `UnsupportedOperation` today.
- `COPY` writes the rows of any query, so it also writes a whole table. Put an `ORDER BY` in the query when the file's row order matters. It answers one row, `Count`, the rows written, which `print` shows. The write replaces an existing file.
- `s.registerParquet(name, path)` names a Parquet file as a table, as the Python example's `register_parquet` does; `read_parquet('<file>')` in the query reads one without a name.
- `COMPRESSION zstd` in the options picks the codec the file is written with, as in DuckDB.
- One file per `COPY`. Add `PARTITION_BY (<columns>)` to write a directory of files partitioned by those columns, as DuckDB does.
- `toArrow()` gives an `apache-arrow` `Table`. An integer column is a 64-bit integer, which a row gives as a `bigint`; `String` writes it without the `n`. `sum` of an integer column is a `DECIMAL(38, 0)`, which `String` writes as its digits.
- Rows come back in no promised order unless the query sorts them, so every query that returns more than one row ends in `ORDER BY`.

## Related

- [How do I read a Parquet file?](../15-read-parquet-file/page.md) (rank 15)
- [How do I write a table to a CSV file?](../11-write-table-csv-file/page.md) (rank 11)
- [How do I write a dataset partitioned by a column?](../97-write-dataset-partitioned-column/page.md) (rank 97)
