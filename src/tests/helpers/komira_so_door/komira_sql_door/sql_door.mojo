# =============================================================================
# komira_sql_door/sql_door.mojo -- SQL text to libkomira's answer, for tests.
# =============================================================================
#
# `SqlDoor.ask` takes one query through these steps and says which one refused:
#
#   parse    tokenize and parse the text                     (sql)
#   bind     bind it against the tables registered here      (sql, parquet_footers)
#   encode   write the bound plan as WirePlanEnvelope bytes  (plan_wire)
#   run      run the bytes with komira_plan_stream           (komira_so_door)
#
# The first three run in the test's process and never call libkomira. `parse`
# and `bind` are `run_sql`'s steps of the same names and carry its messages
# unchanged. A `run` refusal is SoDoor's own error (SO_DOOR_REFUSED, with
# libkomira's step, code and message). Queries only: a COPY or a CREATE TABLE
# AS is refused at `bind` (STATEMENT_NOT_A_QUERY).
#
# A test that changes the plan, or runs it later, takes it from `bind` and gives
# it to `run` or `refusal`. A test whose checks also run on the wrong libraries of
# checks.mojo opens its sessions with `open_sql_door`.
# =============================================================================

from arrow.record_batch import RecordBatch
from arrow.table import Table
from komira_so_door import LIBKOMIRA, SoDoor, SoRefusal, open_door
from parquet_footers.parquet_footers import ParquetFooters
from plan_ir.logical_plan import LogicalPlan
from plan_wire import plan_to_bytes
from sql.sql_binder import bind_statement
from sql.sql_catalog import SqlCatalog
from sql.sql_frontend import plan_from_sql, query_plan
from sql.sql_parser import parse_sql
from sql.sql_token import tokenize
from sql_parquet_catalog.catalog_tables import register_parquet_table

comptime STEP_PARSE = "parse"
comptime STEP_BIND = "bind"
comptime STEP_ENCODE = "encode"
comptime STEP_RUN = "run"

comptime _WRONG_ROW_ABI = 2000
"""The ABI version komira_so_door's stand-in `standin_wrong_row` reports."""


struct SqlAnswer(Movable):
    """The answer to one query: its rows, or the step that refused it and why."""

    var table: Optional[Table]
    """The rows; none when the query was refused."""
    var step: String
    """The `STEP_*` that refused; "" when the query answered."""
    var reason: String
    """The refusing step's own message; "" when the query answered."""

    def __init__(out self, var table: Table):
        self.table = table^
        self.step = String("")
        self.reason = String("")

    def __init__(out self, var step: String, var reason: String):
        self.table = None
        self.step = step^
        self.reason = reason^

    def refused(self) -> Bool:
        return not self.table

    def only_batch(var self) raises -> RecordBatch:
        """The answer's one batch. SQL_DOOR_NO_ANSWER for a refused query,
        SQL_DOOR_NOT_ONE_BATCH for an answer of another number of batches."""
        if not self.table:
            raise Error(String("SQL_DOOR_NO_ANSWER: refused at ") + self.step + ": " + self.reason)
        return only_batch(self.table.take())


struct SqlDoor(Movable):
    """One session: the tables a query names, held in this process, and the
    library that runs the plans bound against them."""

    var door: SoDoor
    var catalog: SqlCatalog
    var _footers: ParquetFooters

    def __init__(out self, var door: SoDoor):
        self.door = door^
        self.catalog = SqlCatalog()
        self._footers = ParquetFooters()

    @staticmethod
    def open(*, workers: Int = 0, memory_budget_bytes: Int = 0) raises -> SqlDoor:
        """A session on the libkomira the build made (`SoDoor.open`)."""
        return SqlDoor(SoDoor.open(workers=workers, memory_budget_bytes=memory_budget_bytes))

    def register_parquet(mut self, name: String, path: String) raises:
        """Register the Parquet files `path` (a file, a glob or a directory)
        as table `name`, with the schema their footers give."""
        register_parquet_table(self.catalog, name, path, self._footers)

    def ask(mut self, text: String) -> SqlAnswer:
        """Run the one query `text`. Footers are read afresh for each query, as
        the engine's own SQL call does. Never raises: a refusal is an answer."""
        self._footers = ParquetFooters()
        var step = String(STEP_PARSE)
        try:
            var statement = parse_sql(tokenize(text))
            step = String(STEP_BIND)
            var plan = query_plan(bind_statement(statement, self.catalog, self._footers))
            step = String(STEP_ENCODE)
            var bytes = plan_to_bytes(plan)
            step = String(STEP_RUN)
            return SqlAnswer(self.door.run(bytes))
        except e:
            return SqlAnswer(step^, String(e))

    def bind(self, text: String) raises -> LogicalPlan:
        """The plan of the one query `text`, its footers read now. Raises the
        parser's or the binder's own error."""
        return plan_from_sql(text, self.catalog, ParquetFooters())

    def run(mut self, plan: LogicalPlan) raises -> Table:
        """The rows of `plan`, encoded and run by the library (`SoDoor.run`)."""
        return self.door.run(plan_to_bytes(plan))

    def refusal(mut self, plan: LogicalPlan) raises -> SoRefusal:
        """The library's refusal of `plan` (`SoDoor.refusal`)."""
        return self.door.refusal(plan_to_bytes(plan))


def only_batch(var table: Table) raises -> RecordBatch:
    """The one batch of `table`. SQL_DOOR_NOT_ONE_BATCH for another number."""
    var chunks = table.take_chunks()
    if len(chunks) != 1:
        raise Error(String("SQL_DOOR_NOT_ONE_BATCH: the answer has ") + String(len(chunks)) + " batches")
    return chunks.swap_remove(0)


def open_sql_door(
    library: Int, *, workers: Int = 2, memory_budget_bytes: Int = 0
) raises -> SqlDoor:
    """A fresh session on the library a `Check` is given (checks.mojo). The
    options are libkomira's alone: the stand-in reads neither."""
    if library == LIBKOMIRA:
        return SqlDoor.open(workers=workers, memory_budget_bytes=memory_budget_bytes)
    return SqlDoor(open_door(library))


def open_wrong_row(path: String) raises -> SqlDoor:
    """A session on komira_so_door's stand-in `standin_wrong_row`, the file at
    `path`: its every call succeeds, and it answers every plan with the same
    four rows (id, city, fare). A test's checks over it must fail."""
    return SqlDoor(SoDoor.open_at(path, expected_abi=_WRONG_ROW_ABI))
