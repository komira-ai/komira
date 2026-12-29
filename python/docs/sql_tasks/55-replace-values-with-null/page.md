# How do I replace specific values such as 'N/A' with null?

`NULLIF(score, -1)` turns one placeholder into NULL, and `CASE WHEN score IN (-1, -99) THEN NULL ELSE score END` turns several. Only a numeric column can be cleaned in SQL today: `NULLIF` over a text column is refused.

The statements are [example.sql](example.sql), and [expected_output.txt](expected_output.txt) is what the SQL shell, `komira-sql` ([src/sql_shell](../../../../src/sql_shell/README.md#the-program)), prints for them: komira's tests run them with it and hold its output to that file, byte for byte.

To run the statements:

1. Save [example.sql](example.sql) in an empty folder.
2. In that folder, run `komira-sql -f example.sql`.

## Notes

- The input file is made in the example itself: `COPY (<query of literal rows>) TO 'contacts.csv' (FORMAT csv, HEADER true)` writes it and answers one column, `Count`, with the number of rows it wrote (4).
- `NULLIF(score, -1)` is NULL where `score` equals -1 and `score` elsewhere. For several placeholders, `CASE WHEN score IN (-1, -99) THEN NULL ELSE score END` takes the whole list. Matching is exact.
- After the replacement the values are real NULLs: `count`, `min` and `sum` skip them. Over the raw column, `min` finds the placeholder -99.
- This form is partial: the text columns keep their placeholders. `NULLIF(city, 'N/A')` over a text column is refused by name today, and so is `read_csv`'s `nullstr` option, which would read a placeholder as NULL (komira-ai/komira#2401). `probe_nullif_text.sql` and `probe_read_nullstr.sql` beside this page try them, and each must fail with the refusal in its `.error.txt`. The day one runs, this page's check goes red, and the page and the catalogue status change with it.
- `count()` and `min()` of an integer column are `BIGINT`, and `sum()` of one is a `DECIMAL(38, 0)`; the example prints both as their digits.

## Related

- [How do I find and fill missing values?](../6-find-fill-missing-values/page.md) (rank 6)
- [How do I drop rows with missing values?](../7-drop-rows-missing-values/page.md) (rank 7)
- [How do I add a column with if/else (case when) logic?](../30-add-column-if-else-logic/page.md) (rank 30)
- How do I convert a column to numbers, turning bad values into null? (rank 60)
