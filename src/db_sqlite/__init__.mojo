"""`db_sqlite` — the SQLite driver for `db`.

`SqliteDatabase` conforms to the backend-generic `SqlDatabase` trait over the
in-process libsqlite3 library. The FFI declarations live in `ffi.mojo`, which
is internal: it is not re-exported here, and only `sqlite_driver.mojo`,
`table_reader.mojo`, `reader_statement.mojo` and `reader_support.mojo` import
it. They hide every
UnsafePointer and opaque handle behind their own surface, so none crosses the
package boundary.

Public surface:
  SqliteArg — one value bound to a query parameter of the reader
  SqliteCondition, SQLITE_OP_EQ, SQLITE_OP_NE, SQLITE_OP_LT, SQLITE_OP_LE,
  SQLITE_OP_GT, SQLITE_OP_GE — one condition the reader may write into a
    table read's WHERE (sqlite_condition.mojo)
  SQLITE_PUSHED_CONDITIONS_MAX, SQLITE_PUSHED_VALUES_MAX — the most conditions
    and bound values one read writes
  SqliteDatabase — the SQLite `SqlDatabase` conformer
  SqlitePartition — how the reader splits a query read into ranges of an
    integer column, read in one read transaction
  SqliteTableReader — a read-only read of a table or query result into Arrow
    record batches
"""

from db_sqlite.partition import SqlitePartition
from db_sqlite.sqlite_arg import SqliteArg
from db_sqlite.sqlite_condition import (
    SQLITE_OP_EQ,
    SQLITE_OP_GE,
    SQLITE_OP_GT,
    SQLITE_OP_LE,
    SQLITE_OP_LT,
    SQLITE_OP_NE,
    SQLITE_PUSHED_CONDITIONS_MAX,
    SQLITE_PUSHED_VALUES_MAX,
    SqliteCondition,
)
from db_sqlite.sqlite_driver import SqliteDatabase
from db_sqlite.table_reader import SqliteTableReader
