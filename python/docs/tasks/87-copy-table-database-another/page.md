# How do I copy a table from one database to another?

Read the table with `komira.read_sql_table` (SQLite or Postgres), take the rows as Arrow, and insert them with the target database's own driver; komira cannot write to a database yet.

<!-- include example.py -->
```python
import sqlite3

import komira

# The source database.
src = sqlite3.connect("source.db")
src.execute("CREATE TABLE customers (id INTEGER, name TEXT, city TEXT, balance REAL)")
src.executemany(
    "INSERT INTO customers VALUES (?, ?, ?, ?)",
    [(1, "Ana", "Lima", 10.5), (2, "Bo", "Oslo", 0.0), (3, "Cy", None, 7.25)],
)
src.commit()
src.close()

# Read: komira returns the whole table as Arrow rows.
rows = komira.read_sql_table("customers", "sqlite:///source.db").sort_values("id").materialize().to_arrow().to_pylist()
print(len(rows), "rows read")

# Write: the target's own driver creates the table and inserts the rows. A list
# of dicts binds to named parameters.
dst = sqlite3.connect("target.db")
dst.execute("CREATE TABLE customers (id INTEGER, name TEXT, city TEXT, balance REAL)")
dst.executemany("INSERT INTO customers VALUES (:id, :name, :city, :balance)", rows)
dst.commit()
dst.close()

# Check: read the copy back with komira and compare it with the source.
copied = komira.read_sql_table("customers", "sqlite:///target.db").sort_values("id").materialize().to_arrow().to_pylist()
print(copied == rows)
for row in copied:
    print(row)
```

Output:

<!-- include expected_output.txt -->
```text
3 rows read
True
{'id': 1, 'name': 'Ana', 'city': 'Lima', 'balance': 10.5}
{'id': 2, 'name': 'Bo', 'city': 'Oslo', 'balance': 0.0}
{'id': 3, 'name': 'Cy', 'city': None, 'balance': 7.25}
```

## Notes

- The connection string is `sqlite:///<path>` (a path relative to the directory the program runs in), `sqlite:////<absolute path>` or `sqlite://<path>`. komira opens the file read-only through its own SQLite library, so the program needs no driver and no SQLAlchemy engine. A path with a query parameter, a fragment, `:memory:` or a `file:` prefix is refused with `DATABASE_LOCATION_REFUSED`, and a connection object of another library (a `sqlite3.Connection`) is refused by name: pass the string.
- The read half is komira's: `read_sql_table` returns the table as a frame, and `materialize().to_arrow().to_pylist()` gives a list of dicts that the driver binds to named parameters. The write half goes through the driver (`sqlite3` ships with Python) because komira has no database write yet: komira-ai/komira#2335 tracks it.
- The target table is created by the driver, so its column types are the ones the program declares. NULL is `None` on both sides.
- The source is read in one statement, so the copy is the table at one moment. The program reads the copy back with komira and compares it with the rows it read, as the check that the copy is whole.
- SQLite and Postgres are read: `komira.read_sql_table("orders", "postgresql://<user>:<password>@<host>/<database>")` returns a Postgres table as a frame, with the password sealed as a credential and never in the plan ([rank 86](../86-read-whole-table-postgres-mysql-sqlite/page.md)). MySQL is not read yet (komira-ai/komira#2334); copying from MySQL reads the table with its driver. The example above copies from SQLite because the check has no Postgres server; the target half is the same.
- The whole table is held in memory between the read and the insert. A table larger than memory is read in batches with `materialize().to_reader()` and inserted batch by batch.

## Related

- [How do I read a whole table from Postgres, MySQL or SQLite?](../86-read-whole-table-postgres-mysql-sqlite/page.md) (rank 86, partial)
- [How do I read a JSON file and write the records to a database?](../22-read-json-file-write-records-database/page.md) (rank 22, partial)
- How do I append rows to an existing database table? (rank 88, gap; no page yet)
