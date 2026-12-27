# How do I loop over the rows of a table?

Read the answer with `toArrow()` and loop over the `Table` with `for ... of`: each row reads a column by name. For a large answer, loop over its record batches with `for await`, and over each batch's rows.

The whole program is [example.ts](example.ts), and what it prints is [expected_output.txt](expected_output.txt): every change to komira runs the program and compares its output with that file byte for byte.

## Notes

- It needs Node.js 22.18 or later, which runs a `.ts` file as it is written (`node example.ts`), and the package `@komira-ai/komira` with its peer `apache-arrow`.
- The CSV file is scanned with `scanCsv('orders.csv', { session: s })`; each `collect()` reads it again.
- Looping row by row is slow in any engine: when the work is a calculation, write it on the frame (`withColumns(col('amount').mul(2))`), and loop only to hand rows to other code.
- `for await` hands over a `Result`'s record batches in order, one at a time, without making one `Table` of them all. The answer is already computed, and held in native memory, when `collect()` resolves: to keep a large answer small, `filter` or `head` the frame. The batch sizes are the engine's: rely on the order of the rows, not on where a batch ends. Leaving the loop early with `break` releases the batches not read.
- A `Result` is read once: use `toArrow()` or `for await`, not both; a second read rejects with `KomiraError`.
- An integer column of the CSV is a 64-bit integer, which a row gives as a `bigint`; a template string writes it without the `n`. An answer with no row loops zero times.
- Rows come back in no promised order unless the frame sorts them, so every frame that returns more than one row ends in `sort`.

## Related

- [How do I turn a query result into pandas, polars or Arrow?](../33-turn-query-result-pandas-polars-arrow/page.md) (rank 33)
- [How do I count the rows of a table?](../62-count-rows-table/page.md) (rank 62)
- [How do I take the first or last N rows?](../65-take-first-last-n-rows/page.md) (rank 65)
- [How do I turn a table into a list of dicts?](../67-turn-table-list-dicts/page.md) (rank 67)
