# How do I keep history of changing rows (slowly changing dimension)?

Build the history rows in SQL with komira (`lag` finds each change, `lead` gives each version its end day), take them as Arrow, store them with the database's own driver (`sqlite3` ships with Python), and read the table back with `komira.read_sql_table`. On the frames the same steps are `groupby("customer")["tier"].shift()`, a filter, and `shift(-1)` over the kept rows (pandas-shaped), or `shift().over("customer")` (polars-shaped), on a frame sorted by customer and day.

The program is [example.py](example.py). komira's tests run it against the built wheel and hold what it prints to [expected_output.txt](expected_output.txt), byte for byte.

## Notes

- This is the type 2 form of a slowly changing dimension: one row per version of a customer, with the day it began (`valid_from`) and the day the next version began (`valid_to`, NULL for the current one). A point-in-time question is then a range test on those two columns, as the last line of the output shows.
- komira computes the versions from the whole snapshot log each run. `lag(tier)` is NULL on a customer's first snapshot and differs from `tier` where the tier changed; the `WHERE` keeps those rows only, and `lead(day_key)` over the kept rows is the start of the next version. The window functions are those of rank 77.
- komira reads the history table back from a SQLite file with `komira.read_sql_table` (a Postgres table reads the same way; MySQL is not read yet: komira-ai/komira#2334). It cannot change the table (komira-ai/komira#2335), so the history is rebuilt from the log rather than extended in place by closing the current row and adding a new one. The driver stores the result.
- komira cannot yet write the rows itself: `probe_native_update.py` beside this page tries `UPDATE` through komira and must fail with the line in `probe_native_update.error.txt`. The day it runs, this page's check goes red, and the page and the catalogue status change with it.
- The days are integers of the form YYYYMMDD, which sort and compare as days do. A DATE column cannot be the argument of `lag` or `lead` yet (the lowering refuses it with `LOWERING_WINDOW_UNSERVED`; integer, float and text columns are served), which is why the days are integers.

## Related

- How do I compare each row with the previous row (lag, lead, change)? (rank 77, works; no page yet)
- How do I upsert rows into a database table? (rank 85, gap; no page yet)
- [How do I append rows to an existing database table?](../88-append-rows-existing-database-table/page.md) (rank 88, partial)
- How do I read a JSON file and write the records to a database? (rank 22, partial)
- [How do I read a whole table from Postgres, MySQL or SQLite?](../86-read-whole-table-postgres-mysql-sqlite/page.md) (rank 86, partial)
- How do I compare two datasets and show the differences? (rank 70, works)
