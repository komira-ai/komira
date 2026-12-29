# =============================================================================
# db_source_postgres/postgres_table_sink.mojo -- a Postgres table as a Sink
# =============================================================================
#
# `PostgresTableSink` is the write-side destination of a plan whose target is a
# table on a Postgres server. It wraps `PostgresTableWriter`, which holds the
# one transaction of the write:
#
#   init_sink(schema)   `PostgresTableWriter.begin`: the checks that need no
#                       row, then the login, the connection, the transaction,
#                       the table and the COPY
#   accept_batch(batch) `PostgresTableWriter.append`: every row of the batch
#   finish()            `PostgresTableWriter.commit`: the rows are in the table
#
# A sink that is dropped before `finish`, or after a call of it refused, rolls
# the write back (the writer's destructor). Every refusal is the writer's own
# message, unchanged.
# =============================================================================

from arrow.record_batch import RecordBatch
from arrow.schema import Schema
from scan_source.sink import Sink

from db_source_postgres.postgres_login import PgLoginSource
from db_source_postgres.postgres_table_writer import (
    PostgresTableWriter,
    PostgresWriteTarget,
)


struct PostgresTableSink[L: PgLoginSource](Sink):
    """The table `target` names, written in `mode` (one of plan_wire's
    `DATABASE_WRITE_*`) through one transaction, with the login `logins` gives
    for the target's credential."""

    var _logins: Self.L
    var _target: PostgresWriteTarget
    var _mode: Int
    var _writer: Optional[PostgresTableWriter[Self.L]]
    var _rows: Int

    def __init__(
        out self, logins: Self.L, target: PostgresWriteTarget, mode: Int
    ):
        """A sink that has touched nothing: the server is first reached by
        `init_sink`."""
        self._logins = logins.copy()
        self._target = target.copy()
        self._mode = mode
        self._writer = None
        self._rows = 0

    def rows(self) -> Int:
        """The rows committed: 0 until `finish` has returned."""
        return self._rows

    def init_sink(mut self, schema: Schema) raises:
        """Begin the write of rows of `schema`.

        Raises:
            The writer's refusals (`PostgresTableWriter.begin`): a location, a
            type or a table it cannot write, a login or a connection that
            fails.
        """
        self._writer = Optional(
            PostgresTableWriter[Self.L].begin(
                self._logins, self._target, self._mode, schema
            )
        )

    def accept_batch(mut self, var rb: RecordBatch) raises:
        """Send every row of `rb`, which holds the columns `init_sink` was
        given.

        Raises:
            The writer's refusals (`PostgresTableWriter.append`), a value that
            cannot be sent named by its row in the write.
        """
        if not self._writer:
            raise Error("PostgresTableSink: init_sink has not been called")
        self._writer.value().append(rb)

    def finish(mut self) raises:
        """Commit the write.

        Raises:
            The writer's refusals (`PostgresTableWriter.commit`).
        """
        if not self._writer:
            raise Error("PostgresTableSink: init_sink has not been called")
        self._rows = self._writer.value().commit()
