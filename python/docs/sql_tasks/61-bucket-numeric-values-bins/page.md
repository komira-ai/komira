# How do I bucket numeric values into bins?

Label each range with `CASE WHEN ... THEN ... ELSE ... END`, or subtract the remainder (`score - score % 20`) to get bins of equal width, and count the rows of each bin with `GROUP BY`.

The statements are [example.sql](example.sql). komira's tests run them with `run_sql.py` against the built wheel and with `run_sql.ts` against the built npm package, and hold what each prints to [expected_output.txt](expected_output.txt), byte for byte.

To run the statements:

1. Save [example.sql](example.sql) in an empty folder.
2. Python: run `pip install komira`, save [run_sql.py](../run_sql.py) in that folder, and run `python run_sql.py` there.
3. TypeScript, on Node.js 22.18 or later: in that folder run `npm init -y`, then `npm pkg set type=module` (`run_sql.ts` uses top-level `await`, which needs an ES module), then `npm install @komira-ai/komira apache-arrow`; save [run_sql.ts](../../../../node/docs/run_sql.ts) in that folder, and run `node run_sql.ts` there.

## Notes

- The input file is made in the example itself: `COPY (<query of literal rows>) TO 'scores.csv' (FORMAT csv, HEADER true)` writes it and answers one column, `Count`, with the number of rows it wrote (7).
- `CASE WHEN` tests its branches in order and takes the first that holds, so write the highest range first. A row that matches none takes the `ELSE` value, or NULL without an `ELSE`; a NULL score matches no `>=` test.
- `score - score % 20` keeps an integer an integer: 95 gives 80, and 100 gives 100, a bin of its own. `/` on two integers answers a `DOUBLE`, so `floor(score / 20) * 20` gives `80.0`, which the Python lines print as `80.0` and the TypeScript lines as `80`; this example prints only integers and strings, so both print the same bytes.
- A bin that no row falls in has no row in the `GROUP BY` result.
- Rows come back in no promised order unless the query sorts them, so every query ends in `ORDER BY`.

## Related

- [How do I add a column with if/else (case when) logic?](../30-add-column-if-else-logic/page.md) (rank 30)
- [How do I add a new column computed from other columns?](../3-add-computed-column/page.md) (rank 3)
- [How do I count the rows of a table?](../62-count-rows-table/page.md) (rank 62)
- [How do I count rows per group?](../35-count-rows-per-group/page.md) (rank 35)
