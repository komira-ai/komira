# How do I process a CSV that does not fit in memory?

Read the file in the query and put the filter and the aggregate there too, so that only the small answer reaches JavaScript; `new Session({ memoryLimit })` caps what a query may hold. Memory use on a file larger than memory was not measured here.

The whole program is [example.ts](example.ts), and what it prints is [expected_output.txt](expected_output.txt): every change to komira runs the program and compares its output with that file byte for byte.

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
