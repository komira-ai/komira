# How do I turn a query result into pandas, polars or Arrow?

`await (await s.sql(query)).toArrow()` gives an `apache-arrow` `Table`, and `for await` over a `Result` gives its record batches. pandas and polars are Python libraries; in JavaScript the answer is Arrow.

The whole program is [example.ts](example.ts), and what it prints is [expected_output.txt](expected_output.txt): every change to komira runs the program and compares its output with that file byte for byte.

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
- How do I write a table to Parquet? (rank 27)
- [How do I process a CSV that does not fit in memory?](../28-process-csv-larger-than-memory/page.md) (rank 28)
