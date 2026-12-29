# How do I compare two datasets and show the differences?

In the SQL text, `FULL JOIN` the two versions on their key and keep the rows with no partner or with different values; `EXCEPT` lists the whole rows of one version that the other does not hold.

The whole program is [example.ts](example.ts), and what it prints is [expected_output.txt](expected_output.txt): every change to komira runs the program and compares its output with that file byte for byte.

## Notes

- It needs Node.js 22.18 or later, which runs a `.ts` file as it is written (`node example.ts`), and the package `@komira-ai/komira` with its peer `apache-arrow`.
- The CSV files are read in the query, with `read_csv('<file>')`, where the Python example registers them with `register_csv`: the package's `registerCsv` checks its arguments and then rejects with `UnsupportedOperation` today.
- The Python example also answers the three questions on pandas-shaped frames (`isin` and `merge`); the TypeScript package has no frame API, so the example asks them in SQL.
- `coalesce` takes the key from whichever side has it, and `CASE` names the kind of difference. Row 2 is the same in both versions, so no query prints it.
- `o.qty <> n.qty` is NULL, not true, when either value is NULL, so on its own it misses row 5, whose old qty is missing (the second query). The first query adds two tests that catch a NULL on one side only. `IS DISTINCT FROM` says the same in two words in DuckDB, and is refused by name today (komira-ai/komira#1218).
- `EXCEPT` compares whole rows and returns distinct rows; `EXCEPT ALL` is refused (komira-ai/komira#1229). A row that changed is in both directions, with its old value and its new one: row 3, and row 5, whose (5, NULL) is not (5, 4).
- Rows come back in no promised order unless the query sorts them, so every query ends in `ORDER BY`.
- `toArrow()` gives an `apache-arrow` `Table`. An integer column of the CSV is a 64-bit integer, which a row gives as a `bigint`; `String` writes it without the `n`. A NULL comes back as `null`, which `print` writes as `NULL`.

## Related

- [How do I find rows in A that are not in B (anti-join)?](../69-anti-join-rows-in-a-not-in-b/page.md) (rank 69)
- [How do I join two tables on a key?](../10-join-two-tables-on-key/page.md) (rank 10)
- [How do I left join and keep unmatched rows?](../36-left-join-keep-unmatched-rows/page.md) (rank 36)
- [How do I join on multiple columns?](../73-join-multiple-columns/page.md) (rank 73)
