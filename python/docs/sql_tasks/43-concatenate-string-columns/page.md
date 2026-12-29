# How do I concatenate string columns?

Call `concat` on the columns and the text between them, or `concat_ws` with a separator, in the `SELECT` list.

The statements are [example.sql](example.sql). komira's tests run them with `run_sql.py` against the built wheel and hold what it prints to [expected_output.txt](expected_output.txt), byte for byte.

To run the statements:

1. Save [example.sql](example.sql) in an empty folder.
2. Python: run `pip install komira`, save [run_sql.py](../run_sql.py) in that folder, and run `python run_sql.py` there.

## Notes

- This form is partial: the `||` operator, the spelling most SQL uses, is refused by name today (`probe_pipe_operator.sql` holds the refusal). DuckDB's `a || b` is NULL when either side is NULL, and the engine cannot yet return a NULL string to do the same (komira-ai/komira#2373). `concat` gives the same answer wherever no value is NULL.
- The input file is made in the example itself: `COPY (<query of literal rows>) TO 'people.csv' (FORMAT csv, HEADER true, QUOTE '')` writes the file and answers one column, `Count`, with the number of rows it wrote (3).
- `QUOTE ''` makes `COPY` write no quotes, so Bo's empty middle initial is an empty field, which `read_csv` reads back as NULL. With the default quote `COPY` writes it as `""`, which reads back as an empty string, and `concat_ws` keeps an empty string: Bo's name would have two spaces. A literal NULL string is refused today in a query of literal rows.
- `concat` joins its arguments as they are and skips a NULL one. `concat_ws(sep, ...)` puts `sep` between the values and skips a NULL one together with its separator, so Bo's name has one space, not two.
- Every value the example prints is an integer or a string.
- Rows come back in no promised order unless the query sorts them, so each query ends in `ORDER BY`.

## Related

- How do I filter rows where a text column contains a substring? (rank 41)
- [How do I lowercase, trim and replace text in a column?](../42-lowercase-trim-replace-text-column/page.md) (rank 42)
- [How do I split a string column into several columns?](../44-split-string-column-columns/page.md) (rank 44)
