"""`db_sqlite` — the SQLite driver for `db`.

`SqliteDatabase` conforms to the backend-generic `SqlDatabase` trait over the
in-process libsqlite3 library. The FFI declarations live in `ffi.mojo`, which
is internal: it is not re-exported here, and only `sqlite_driver.mojo` and
`table_reader.mojo` import it. Both hide every UnsafePointer and opaque handle
behind their own surface, so none crosses the package boundary.

Public surface:
  SqliteDatabase — the SQLite `SqlDatabase` conformer
  SqliteTableReader — a read-only read of a table or query result into Arrow
    record batches
"""

from db_sqlite.sqlite_driver import SqliteDatabase
from db_sqlite.table_reader import SqliteTableReader
