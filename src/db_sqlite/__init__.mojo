"""`db_sqlite` — the SQLite driver for `db`.

`SqliteDatabase` conforms to the backend-generic `SqlDatabase` trait over the
in-process libsqlite3 library. The FFI declarations live in `ffi.mojo`, which
is internal: it is not re-exported here, and only `sqlite_driver.mojo`,
`table_reader.mojo`, `reader_support.mojo`, `table_writer.mojo` and
`writer_support.mojo` import it. They hide every UnsafePointer and opaque
handle behind their own surface, so none crosses the package boundary.

Public surface:
  SqliteArg — one value bound to a query parameter of the reader
  SqliteDatabase — the SQLite `SqlDatabase` conformer
  SqlitePartition — how the reader splits a query read into ranges of an
    integer column, read in one read transaction
  SqliteTableReader — a read-only read of a table or query result into Arrow
    record batches
  SqliteTableWriter — Arrow record batches written into one table in one
    transaction
  TABLE_WRITE_APPEND_OR_CREATE, TABLE_WRITE_CREATE,
  TABLE_WRITE_DELETE_ROWS_OR_CREATE, TABLE_WRITE_REPLACE — the write modes
"""

from db_sqlite.partition import SqlitePartition
from db_sqlite.sqlite_arg import SqliteArg
from db_sqlite.sqlite_driver import SqliteDatabase
from db_sqlite.table_reader import SqliteTableReader
from db_sqlite.table_writer import (
    SqliteTableWriter,
    TABLE_WRITE_APPEND_OR_CREATE,
    TABLE_WRITE_CREATE,
    TABLE_WRITE_DELETE_ROWS_OR_CREATE,
    TABLE_WRITE_REPLACE,
)
