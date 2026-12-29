# How do I replace specific values such as 'N/A' with null?

In the SQL text, `NULLIF(score, -1)` turns one placeholder into NULL, and `CASE WHEN score IN (-1, -99) THEN NULL ELSE score END` turns several. Only a numeric column can be cleaned in SQL today: `NULLIF` over a text column is refused.

The whole program is [example.ts](example.ts), and what it prints is [expected_output.txt](expected_output.txt): every change to komira runs the program and compares its output with that file byte for byte.

## Notes

- It needs Node.js 22.18 or later, which runs a `.ts` file as it is written (`node example.ts`), and the package `@komira-ai/komira` with its peer `apache-arrow`.
- The CSV file is read in the query, with `read_csv('contacts.csv')`, where the Python example registers it with `register_csv`: the package's `registerCsv` checks its arguments and then rejects with `UnsupportedOperation` today.
- The Python example also replaces the text placeholders with the pandas-shaped `replace` and the polars-shaped `when/then/otherwise`; the package's lazy frame has `when` too, but its SQL cannot clean a text column yet, so this SQL example cleans the numeric one.
- `NULLIF(score, -1)` is NULL where `score` equals -1 and `score` elsewhere. For several placeholders, `CASE WHEN score IN (-1, -99) THEN NULL ELSE score END` takes the whole list. Matching is exact.
- After the replacement the values are real NULLs: `count`, `min` and `sum` skip them. Over the raw column, `min` finds the placeholder -99.
- This form is partial: the text columns keep their placeholders. `NULLIF(city, 'N/A')` over a text column is refused by name today, and so is `read_csv`'s `nullstr` option, which would read a placeholder as NULL (komira-ai/komira#2401). `probe_nullif_text.ts` and `probe_read_nullstr.ts` beside this page try them, and each must fail with the line in its `.error.txt`. The day one runs, this page's check goes red, and the page and the catalogue status change with it.
- `toArrow()` gives an `apache-arrow` `Table`. `count()` and `min()` of an integer column are 64-bit integers, which a row gives as a `bigint`, and `String` writes them without the `n`; `sum()` of one is a `DECIMAL(38, 0)`, and `String` writes its value as its digits.

## Related

- [How do I find and fill missing values?](../6-find-fill-missing-values/page.md) (rank 6)
- [How do I drop rows with missing values?](../7-drop-rows-missing-values/page.md) (rank 7)
- [How do I add a column with if/else (case when) logic?](../30-add-column-if-else-logic/page.md) (rank 30)
- How do I convert a column to numbers, turning bad values into null? (rank 60)
