# How do I compare two datasets and show the differences?

`join` the two versions on their key with `how: "full"` and keep the rows with no partner or with different values; a row of one version that the other does not hold is found by stacking the versions with `concat` and grouping by the whole row.

The whole program is [example.ts](example.ts), and what it prints is [expected_output.txt](expected_output.txt): every change to komira runs the program and compares its output with that file byte for byte.

## Notes

- It needs Node.js 22.18 or later, which runs a `.ts` file as it is written (`node example.ts`), and the package `@komira-ai/komira` with its peer `apache-arrow`.
- The CSV files are read with `scanCsv('<file>')`, and each version's columns are renamed with `alias` (`old_id`, `old_qty`, `new_id`, `new_qty`), so the joined frame says which side a row came from: a full join keeps both keys when `coalesce` is not set.
- `coalesce("old_id", "new_id")` takes the key from whichever side has it, and `when` names the kind of difference. Row 2 is the same in both versions, so no frame prints it.
- `old_qty.neq(new_qty)` is null, not true, when either value is null, so on its own it misses row 5, whose old qty is missing (the second frame). The first frame adds two tests that catch a null on one side only.
- A null key matches nothing in a join, so a join cannot compare whole rows that hold a null. The last two frames stack the two versions with a flag for the side, group by `id` and `qty` (a `groupBy` puts two nulls in one group), and keep the groups whose smallest flag is that of the first version. A row that changed is in both directions, with its old value and its new one: row 3, and row 5, whose (5, null) is not (5, 4).
- Rows come back in no promised order unless the frame sorts them, so every frame ends in `sort`.
- `toArrow()` gives an `apache-arrow` `Table`. An integer column of the CSV is a 64-bit integer, which a row gives as a `bigint`; `String` writes it without the `n`. A null comes back as `null`, which `print` writes as `NULL`.

## Related

- [How do I find rows in A that are not in B (anti-join)?](../69-anti-join-rows-in-a-not-in-b/page.md) (rank 69)
- [How do I join two tables on a key?](../10-join-two-tables-on-key/page.md) (rank 10)
- [How do I left join and keep unmatched rows?](../36-left-join-keep-unmatched-rows/page.md) (rank 36)
- [How do I join on multiple columns?](../73-join-multiple-columns/page.md) (rank 73)
