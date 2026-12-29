# How do I loop over the rows of a table?

Run the frame, then loop over `materialize().to_arrow().to_pylist()`, a list of one dict per row; for a table too big to hold, loop over the batches of `materialize().to_reader()`.

The program is [example.py](example.py). komira's tests run it against the built wheel and hold what it prints to [expected_output.txt](expected_output.txt), byte for byte.

## Notes

- Looping row by row is slow in any engine: when the work is a calculation, write it as a column expression on the frame (`df.assign(double=df["amount"] * 2)`), and loop only to hand rows to other Python code.
- A komira frame is a plan, not rows, so `for row in df` raises `UnsupportedOperation`, and `df.iterrows()`, `itertuples()` and `items()` raise `AttributeError` ("needs the rows: run the frame with materialize()..."). Write `df.materialize().to_arrow().to_pylist()` instead.
- A `Result` is read once: use `to_arrow()` or `to_reader()`, not both.
- `to_reader()` gives `pyarrow` record batches; the batch sizes are the engine's, so rely on the order of rows, not on where a batch ends.
- Rows come back in no promised order unless the frame is sorted: add `sort_values`.

## Related

- How do I turn a table into a list of dicts? (rank 67, works)
- How do I count the rows of a table? (rank 62, works)
- How do I take the first or last N rows? (rank 65, works)
- [How do I turn a query result into pandas, polars or Arrow?](../33-turn-query-result-pandas-polars-arrow/page.md) (rank 33, works)
