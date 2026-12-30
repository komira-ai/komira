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
# The sink holds the reactor its caller moved in, a reactor of the runtime `RT`
# the caller drives, until `init_sink` moves it into the writer; it starts no
# runtime (docs/design/work_stealing_runtime.md, "A library never picks or
# starts a runtime"). A second `init_sink` is refused, as the reactor is the
# first one's writer's.
#
# A sink that is dropped before `finish`, or after a call of it refused, rolls
# the write back (the writer's destructor). Every refusal is the writer's own
# message, unchanged.
# =============================================================================

from arrow.record_batch import RecordBatch
from arrow.schema import Schema
from async_rt.reactor.reactor import Reactor
from async_rt.runtime.runtime_trait import Runtime
from scan_source.sink import Sink

from db_source_postgres.postgres_login import PgLoginSource
from db_source_postgres.postgres_table_writer import (
    PostgresTableWriter,
    PostgresWriteTarget,
)


struct PostgresTableSink[L: PgLoginSource, RT: Runtime](Sink):
    """The table `target` names, written in `mode` (one of plan_wire's
    `DATABASE_WRITE_*`) through one transaction, with the login `logins` gives
    for the target's credential, on the reactor of `RT` its caller moves in.
    """

    var _logins: Self.L
    var _target: PostgresWriteTarget
    var _mode: Int
    var _reactor: Optional[Reactor[Self.RT.Sink]]
    var _writer: Optional[PostgresTableWriter[Self.L, Self.RT]]
    var _rows: Int

    def __init__(
        out self,
        logins: Self.L,
        target: PostgresWriteTarget,
        mode: Int,
        var reactor: Reactor[Self.RT.Sink],
    ):
        """A sink that has touched nothing: the server is first reached by
        `init_sink`, on `reactor`, the caller's."""
        self._logins = logins.copy()
        self._target = target.copy()
        self._mode = mode
        self._reactor = Optional[Reactor[Self.RT.Sink]](reactor^)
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
            fails. A second call, whose reactor the first call's writer
            holds.
        """
        if not self._reactor:
            raise Error("PostgresTableSink: init_sink has been called already")
        self._writer = Optional(
            PostgresTableWriter[Self.L, Self.RT].begin(
                self._logins,
                self._target,
                self._mode,
                schema,
                self._reactor.take(),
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
