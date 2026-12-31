"""The Parquet files of a test registered in its own process, and the libkomira
that runs the plans bound against them: SQL text is bound and encoded here
(sql, parquet_footers, plan_wire), and only plan bytes reach the library."""

from arrow.table import Table
from komira_decimal_compare_conformance.answers import (
    Answer,
    read_answer,
    where_query,
)
from komira_so_door import SoDoor
from parquet_footers.parquet_footers import ParquetFooters
from plan_ir.logical_plan import LogicalPlan
from plan_wire import plan_to_bytes
from runtime_paths import data_path
from sql.sql_catalog import SqlCatalog
from sql.sql_frontend import plan_from_sql
from sql_parquet_catalog.catalog_tables import register_parquet_table

comptime WORKERS = 2


struct Session(Movable):
    var _door: SoDoor
    var _catalog: SqlCatalog
    var _footers: ParquetFooters

    def __init__(out self, var door: SoDoor, tables: List[String]) raises:
        """`door`, with `<table>.parquet` registered as `<table>` for each of
        `tables`."""
        self._door = door^
        self._catalog = SqlCatalog()
        self._footers = ParquetFooters()
        for i in range(len(tables)):
            register_parquet_table(
                self._catalog,
                tables[i],
                data_path(tables[i] + ".parquet"),
                self._footers,
            )

    @staticmethod
    def libkomira(tables: List[String]) raises -> Session:
        """A session on the libkomira the build made."""
        return Session(SoDoor.open(workers=WORKERS), tables)

    def bind(self, text: String) raises -> LogicalPlan:
        """The plan of the query `text`. Raises the SQL front end's refusal."""
        return plan_from_sql(text, self._catalog, self._footers)

    def run(mut self, text: String) raises -> Table:
        """The rows libkomira answers `text` with. Raises the front end's
        refusal, or the library's (SO_DOOR_REFUSED)."""
        return self._door.run(plan_to_bytes(self.bind(text)))

    def ask(mut self, table: String, where_text: String) -> Answer:
        """The rows of `table` that `where_text` keeps. A refusal is the front
        end's or libkomira's, and holds none of the library's error code and
        status: `judge` looks for the type the message names. Any other error
        is a failure."""
        var bound: LogicalPlan
        try:
            bound = self.bind(where_query(table, where_text))
        except e:
            return Answer.refused("bind: " + String(e))
        var plan: List[UInt8]
        try:
            plan = plan_to_bytes(bound)
        except e:
            return Answer.failed(String(e))
        try:
            var rows = self._door.run(plan)
            if rows.num_chunks() != 1:
                raise Error(
                    "the answer has " + String(rows.num_chunks()) + " batches, not 1"
                )
            return read_answer(rows.chunk(0))
        except e:
            if not String(e).startswith("SO_DOOR_REFUSED: "):
                return Answer.failed(String(e))
        try:
            return Answer.refused(self._door.refusal(plan).message)
        except e:
            return Answer.failed(String(e))
