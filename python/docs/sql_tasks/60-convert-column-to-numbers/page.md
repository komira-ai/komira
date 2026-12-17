# How do I convert a column to numbers, turning bad values into null?

Keep each value that matches a number's pattern (`regexp_full_match`) and an empty string for the rest, write the result to a file with `COPY`, and read that file back: `read_csv` reads the column as numbers, with NULL in the empty fields. SQL's `TRY_CAST`, which would do it in one query, is not served yet.

The statements are [example.sql](example.sql). komira's tests run them with `run_sql.py` against the built wheel and with `run_sql.ts` against the built npm package, and hold what each prints to [expected_output.txt](expected_output.txt), byte for byte.

To run the statements:

1. Save [example.sql](example.sql) in an empty folder.
2. Python: run `pip install komira`, save [run_sql.py](../run_sql.py) in that folder, and run `python run_sql.py` there.
3. TypeScript, on Node.js 22.18 or later: in that folder run `npm init -y`, then `npm pkg set type=module` (`run_sql.ts` uses top-level `await`, which needs an ES module), then `npm install @komira-ai/komira apache-arrow`; save [run_sql.ts](../../../../node/docs/run_sql.ts) in that folder, and run `node run_sql.ts` there.

## Notes

- This form is partial: it converts plain integer and decimal spellings, through a file, and leaves the one-query conversion and DuckDB's other number spellings (such as `1e3`) undone. SQL `TRY_CAST`, which turns text that is not a number into NULL, is refused by name today, and so is `CAST` from text to a number (komira-ai/komira#2402). `probe_try_cast.sql` beside this page tries `TRY_CAST` and must fail with the line in `probe_try_cast.error.txt`. The day it runs, this page's check goes red, and the page and the catalogue status change with it.
- So the example converts through a file: the `CASE` keeps the text of a value that matches the pattern and writes an empty string for the rest, and `read_csv` infers the new file's `count` as `BIGINT` and its `level` as `DOUBLE`, an empty field as NULL. The `CASE` needs its `ELSE ''`: a `CASE` over text with no `ELSE` (a NULL `ELSE`) is refused by name today, and so is `NULLIF` over text.
- The patterns take an optional sign, digits and, for `level`, an optional point with digits. Widen them if your data spells numbers another way, such as `1e3` or ` 7` with a space.
- The input file is made in the example itself: `COPY (<query of literal rows>) TO 'readings.csv' (FORMAT csv, HEADER true)` writes it and answers one column, `Count`, with the number of rows it wrote (5). Because `oops` and `n/a` are not numbers, `read_csv` reads `count` and `level` as text, and sensor d's empty fields as NULL.
- `sum` and `avg` skip the NULLs: the count sum is 22 and the mean of 12.5, 7 and 3.25 is 7.58.
- A `DOUBLE` value prints as `7.0` from the Python lines and `7` from the TypeScript lines, so the example prints `level` and the mean in hundredths, `CAST(round(x * 100) AS BIGINT)`. The mean is rounded in an outer query: a cast around an aggregate (`CAST(round(avg(level) * 100) AS BIGINT)`) is refused by name today.
- Rows come back in no promised order unless the query sorts them, so every query that returns more than one row ends in `ORDER BY`.

## Related

- [How do I change a column's data type?](../12-change-column-data-type/page.md) (rank 12)
- [How do I find and fill missing values?](../6-find-fill-missing-values/page.md) (rank 6)
- How do I replace specific values such as 'N/A' with null? (rank 55)
- How do I validate data: nulls, uniqueness, ranges? (rank 59)
