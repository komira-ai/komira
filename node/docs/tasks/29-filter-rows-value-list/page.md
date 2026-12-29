# How do I filter rows where a value is in a list?

Use `filter(col("region").isIn(["east", "north"]))` on a lazy frame; put `.not()` after `isIn(...)` to keep the other rows. A list in a variable is passed as it is.

The whole program is [example.ts](example.ts), and what it prints is [expected_output.txt](expected_output.txt): every change to komira runs the program and compares its output with that file byte for byte.

## Notes

- It needs Node.js 22.18 or later, which runs a `.ts` file as it is written (`node example.ts`), and the package `@komira-ai/komira` with its peer `apache-arrow`.
- `scanCsv("orders.csv")` reads the file when the frame is collected; the first line names the columns.
- `isIn` takes an array of values, strings or numbers, at most 64 of them, and is true for the rows whose value equals one of them. `.not()` turns that into the rows whose value is in none of them.
- A row whose value is null is in no list, so `isIn` gives null for it and `filter` drops it, with `isIn(...)` and with `isIn(...).not()` alike. This file has no missing region, so the two frames of the example split all six rows.
- `toArrow()` gives an `apache-arrow` `Table`. An integer column of the CSV is a 64-bit integer, which a row gives as a `bigint`; `String` writes it without the `n`.
- Rows come back in no promised order unless the frame sorts them, so each frame ends in `sort("order_id")`.

## Related

- [How do I select columns and filter rows?](../2-select-columns-filter-rows/page.md) (rank 2)
- [How do I add a column with if/else (case when) logic?](../30-add-column-if-else-logic/page.md) (rank 30)
- [How do I filter rows where a text column contains a substring?](../41-filter-rows-text-column-contains-substring/page.md) (rank 41)
