# =============================================================================
# db_source_sqlite/sqlite_table_sink.mojo -- a SQLite table as a Sink
# =============================================================================
#
# `SqliteTableSink` is the write-side destination of a plan whose target is a
# table in a SQLite file. It wraps `db_sqlite.SqliteTableWriter`, which holds
# the one transaction of the write:
#
#   init_sink(schema)   `SqliteTableWriter.begin`: the checks that need no row,
#                       then the file, the transaction and the prepared INSERT
#   accept_batch(batch) `SqliteTableWriter.append`: every row of the batch
#   finish()            `SqliteTableWriter.commit`: the rows are in the file
#
# A sink that is dropped before `finish`, or after a call of it refused, rolls
# the write back and removes the file the write created (the writer's
# destructor). Every refusal is the writer's own message, unchanged.
# =============================================================================

from arrow.record_batch import RecordBatch
from arrow.schema import Schema
from db_sqlite import SqliteTableWriter
from scan_source.sink import Sink


struct SqliteTableSink(Sink):
    """The table `table` of the SQLite file `path`, written in `mode` (one of
    `db_sqlite.TABLE_WRITE_*`) through one transaction that waits at most
    `busy_timeout_ms` for a lock."""

    var _path: String
    var _table: String
    var _mode: Int
    var _busy_timeout_ms: Int
    var _writer: Optional[SqliteTableWriter]
    var _rows: Int

    def __init__(
        out self,
        path: String,
        table: String,
        mode: Int,
        busy_timeout_ms: Int,
    ):
        """A sink that has touched nothing: the file is first opened by
        `init_sink`."""
        self._path = path
        self._table = table
        self._mode = mode
        self._busy_timeout_ms = busy_timeout_ms
        self._writer = None
        self._rows = 0

    def rows(self) -> Int:
        """The rows committed: 0 until `finish` has returned."""
        return self._rows

    def init_sink(mut self, schema: Schema) raises:
        """Begin the write of rows of `schema`.

        Raises:
            The writer's refusals (`SqliteTableWriter.begin`): a location, a
            type or a table it cannot write, a locked file.
        """
        self._writer = Optional(
            SqliteTableWriter.begin(
                self._path,
                self._table,
                self._mode,
                schema,
                self._busy_timeout_ms,
            )
        )

    def accept_batch(mut self, var rb: RecordBatch) raises:
        """Insert every row of `rb`, which holds the columns `init_sink` was
        given.

        Raises:
            The writer's refusals (`SqliteTableWriter.append`), the first row
            that fails named by its number in the write.
        """
        if not self._writer:
            raise Error("SqliteTableSink: init_sink has not been called")
        self._writer.value().append(rb)

    def finish(mut self) raises:
        """Commit the write.

        Raises:
            The writer's refusals (`SqliteTableWriter.commit`).
        """
        if not self._writer:
            raise Error("SqliteTableSink: init_sink has not been called")
        self._rows = self._writer.value().commit()
