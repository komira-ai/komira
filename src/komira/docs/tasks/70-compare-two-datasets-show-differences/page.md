# How do I compare two datasets and show the differences?

Line the two versions up with a full join on the key, `stock_old.join(stock_new, on="id", how="full", suffix="_new")`, and keep the rows that have no partner or whose values differ.

The whole program is [example.mojo](example.mojo), and what it prints is [expected_output.txt](expected_output.txt): every change to komira runs the program and compares what it prints with that file byte for byte.

## Notes

- It needs the Mojo package `komira`, which runs the frame through the komira engine's shared library. The example uses the frame, polars-shaped; it passes no SQL text.
- A full join keeps both keys, `id` and `id_new` here: a NULL `id_new` is a removed row and a NULL `id` an added one. `col("id").fill_null(col("id_new"))` gives one key for every row, and `when(...).then(...).otherwise(...)` names the kind of difference.
- `!=` of two values is NULL, not true, when either is NULL, so `col("qty") != col("qty_new")` alone misses row 5, whose old qty is missing, as the second table shows. The full comparison also tests a NULL on one side against a value on the other.
- An anti join on every column, `join(other, ["id", "qty"], how="anti")`, keeps the rows of one version that the other does not hold, as SQL's `EXCEPT` does here. It differs for a row with a NULL in both versions: a NULL key matches nothing, so the anti join keeps that row on both sides, where `EXCEPT` treats the two NULLs as equal and drops it.
- A join gives its rows in no order; `sort` gives them one.

## Related

- [How do I join two tables on a key?](../10-join-two-tables-on-key/page.md) (rank 10)
- [How do I remove duplicate rows?](../13-remove-duplicate-rows/page.md) (rank 13)
- [How do I find rows in A that are not in B (anti-join)?](../69-anti-join-rows-in-a-not-in-b/page.md) (rank 69)
