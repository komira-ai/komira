# How do I keep history of changing rows (slowly changing dimension)?

Build the history rows on a frame sorted by customer and day (`groupby("customer")["tier"].shift()` finds each change, a filter keeps it, and `shift(-1)` over the kept rows gives each version its end day; on the polars-shaped frame, `shift().over("customer")`), take them as Arrow, store them with the database's own driver (`sqlite3` ships with Python), and read the table back with `komira.read_sql_table`.

The program is [example.py](example.py). komira's tests run it against the built wheel and hold what it prints to [expected_output.txt](expected_output.txt), byte for byte.

## Notes

- This is the type 2 form of a slowly changing dimension: one row per version of a customer, with the day it began (`valid_from`) and the day the next version began (`valid_to`, NULL for the current one). A point-in-time question is then a range test on those two columns, as the last line of the output shows.
- komira computes the versions from the whole snapshot log each run. The previous tier (`shift()`) is missing on a customer's first snapshot and differs from `tier` where the tier changed; the filter keeps those rows only, and the next row's day (`shift(-1)`) over the kept rows is the start of the next version. `shift` reads the frame's sort, so the frame is sorted by customer and day first; these are the verbs of rank 77.
- komira reads the history table back from a SQLite file with `komira.read_sql_table` (a Postgres table reads the same way; MySQL is not read yet: komira-ai/komira#2334). It cannot change the table (komira-ai/komira#2335), so the history is rebuilt from the log rather than extended in place by closing the current row and adding a new one. The driver stores the result.
- komira cannot yet change rows of the table itself: `probe_native_update.py` beside this page tries `UPDATE` through komira and must fail with the line in `probe_native_update.error.txt`. The day it runs, this page's check goes red, and the page and the catalogue status change with it.
- The days are integers of the form YYYYMMDD, which sort and compare as days do. `shift` reads integer, float, string and timestamp columns and refuses a DATE column by name ([rank 77](../77-compare-row-previous-row/page.md)), which is why the days are integers.

## Related

- How do I compare each row with the previous row (lag, lead, change)? (rank 77, works; no page yet)
- How do I upsert rows into a database table? (rank 85, gap; no page yet)
- [How do I append rows to an existing database table?](../88-append-rows-existing-database-table/page.md) (rank 88, partial)
- How do I read a JSON file and write the records to a database? (rank 22, partial)
- [How do I read a whole table from Postgres, MySQL or SQLite?](../86-read-whole-table-postgres-mysql-sqlite/page.md) (rank 86, partial)
- How do I compare two datasets and show the differences? (rank 70, works)
