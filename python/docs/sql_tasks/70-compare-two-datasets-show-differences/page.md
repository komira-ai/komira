# How do I compare two datasets and show the differences?

`FULL JOIN` the two versions on their key and keep the rows with no partner or with different values; `EXCEPT` lists the whole rows of one version that the other does not hold.

The statements are [example.sql](example.sql), and [expected_output.txt](expected_output.txt) is what the SQL shell, `komira-sql` ([src/sql_shell](../../../../src/sql_shell/README.md#the-program)), prints for them: komira's tests run them with it and hold its output to that file, byte for byte.

To run the statements:

1. Save [example.sql](example.sql) in an empty folder.
2. In that folder, run `komira-sql -f example.sql`.

## Notes

- The two input files are made in the example itself: each `COPY (<query of literal rows>) TO '<file>.csv' (FORMAT csv, HEADER true)` writes one file and answers one column, `Count`, with the number of rows it wrote (4 and 4). The files are read in the query, with `read_csv('<file>')`.
- `coalesce` takes the key from whichever side has it, and `CASE` names the kind of difference. Row 2 is the same in both versions, so no query prints it.
- `o.qty <> n.qty` is NULL, not true, when either value is NULL, so on its own it misses row 5, whose old qty is missing (the second query). The first query adds two tests that catch a NULL on one side only. `IS DISTINCT FROM` says the same in two words in DuckDB, and is refused by name today (komira-ai/komira#1218).
- `EXCEPT` compares whole rows and returns distinct rows; `EXCEPT ALL` is refused (komira-ai/komira#1229). A row that changed is in both directions, with its old value and its new one: row 3, and row 5, whose (5, NULL) is not (5, 4).
- Rows come back in no promised order unless the query sorts them, so every query ends in `ORDER BY`.
- Every value the example prints is an integer, a string or NULL.

## Related

- [How do I find rows in A that are not in B (anti-join)?](../69-anti-join-rows-in-a-not-in-b/page.md) (rank 69)
- [How do I join two tables on a key?](../10-join-two-tables-on-key/page.md) (rank 10)
- [How do I left join and keep unmatched rows?](../36-left-join-keep-unmatched-rows/page.md) (rank 36)
- [How do I join on multiple columns?](../73-join-multiple-columns/page.md) (rank 73)
