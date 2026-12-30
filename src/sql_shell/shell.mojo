# =============================================================================
# sql_shell/shell.mojo -- SqlShell: a catalog, its footers and libkomira
# =============================================================================
#
# The SQL shell's library: what the SQL process holds for one session. It owns
# the table catalog (`sql.sql_catalog.SqlCatalog`) and the Parquet footer
# reader (`parquet_footers.ParquetFooters`) the binder reads, binds and
# encodes each statement in this process (`statement.plan_statement`), and
# runs the plan bytes through libkomira's plan door (komira_plan_stream),
# opened at run time (`_libkomira`). libkomira never sees SQL text and holds
# no table name: a plan's scans carry their own sources.
#
# `CREATE TABLE <t> AS <query>` runs once the shell is given a directory for
# its tables (`use_table_dir`): the query's answer is written through the plan
# door as a Parquet file in that directory, `table_<n>.parquet` for the n-th
# table this shell creates, and the file is registered as `t` (the table it
# replaces, under `CREATE OR REPLACE`, is dropped from the catalog; its file
# stays until the directory is removed). The shell never removes the
# directory: whoever gave it does. With no directory, `CREATE TABLE AS` is
# refused as before (`STATEMENT_NOT_A_QUERY`).
#
# A run given a `SigintMark` (read while the caller holds a `SigintLatch`)
# runs under a run handle (komira_plan_stream_run, on a library of ABI 1.12
# or later) and is cancelled by a SIGINT that came after the mark; on an
# older library it runs with komira_plan_stream, which nothing cancels, and
# the SIGINT stays counted for the caller to act on after it.
#
# The footer reader is replaced when each statement starts, so the footers a
# statement binds with are read as the files are then, as the engine's own
# context does for each query; the door reads the footers again for lowering.

from arrow.table import Table
from parquet_footers.parquet_footers import ParquetFooters
from sql.sql_catalog import SqlCatalog
from sql_parquet_catalog.catalog_tables import register_parquet_table

from ._libkomira import (
    Libkomira,
    SONAME,
    can_cancel,
    free_context,
    new_context,
    open_libkomira,
    stream_plan,
    stream_plan_run,
)
from .interrupt import SigintMark
from .refusal import STEP_EXECUTE, ShellRefusal
from .statement import ShellPlan, plan_statement


struct SqlShell(Movable):
    """One session of the SQL shell: a table catalog, the footer reader the
    binder reads, and one context of libkomira that runs its plans. Movable,
    not Copyable: it owns the context, freed when it is dropped."""

    var catalog: SqlCatalog
    """The tables a statement names. `register_parquet` adds a Parquet table;
    any other source is added through `SqlCatalog`'s own calls."""
    var _footers: ParquetFooters
    var _library: Libkomira
    var _context: Int
    var _table_dir: String
    var _tables_created: Int

    def __init__(
        out self,
        library_path: String = String(SONAME),
        workers: Int = 0,
        memory_limit: Int = 0,
    ) raises:
        """A shell over the libkomira at `library_path` (by default its file
        name, `libkomira.so` or `libkomira.dylib`, found on the loader's
        search path), whose engine runs `workers` workers within
        `memory_limit` bytes (0 for either is the host's own value).

        Raises:
            LIBKOMIRA_NOT_LOADED, LIBKOMIRA_VERSION_UNSUPPORTED or
            LIBKOMIRA_CONTEXT_NOT_CREATED.
        """
        var library = open_libkomira(library_path)
        var context = new_context(library, workers, memory_limit)
        self.catalog = SqlCatalog()
        self._footers = ParquetFooters()
        self._library = library^
        self._context = context
        self._table_dir = String("")
        self._tables_created = 0

    def __deinit__(deinit self):
        free_context(self._library, self._context)

    def register_parquet(mut self, name: String, path: String) raises:
        """Register Parquet files `path` as table `name`, with the schema
        their own footers give (`sql_parquet_catalog.catalog_tables.register_parquet_table`):
        `path` is a file, a glob or a directory, and Hive `key=value`
        directories become columns. Nothing is registered when a footer does
        not read.

        Raises:
            Error naming `path` when it is not readable flat Parquet, when no
            file matches or when the files' schemas differ.
        """
        register_parquet_table(self.catalog, name, path, self._footers)

    def use_table_dir(mut self, dir: String):
        """Let `CREATE TABLE AS` run: each table it creates is a Parquet file
        in the existing directory `dir`, which the caller removes when it is
        done with the shell."""
        self._table_dir = dir

    def plan_bytes(mut self, sql: String) raises ShellRefusal -> ShellPlan:
        """The plan bytes of the one statement `sql` against this shell's
        catalog (`statement.plan_statement`), with footers read afresh: a
        `CREATE TABLE AS` writes the next table file of the table directory,
        when the shell has one. Nothing runs."""
        self._footers = ParquetFooters()
        var table_file = String("")
        if self._table_dir.byte_length() > 0:
            table_file = (
                self._table_dir + "/table_" + String(self._tables_created + 1)
                + ".parquet"
            )
        return plan_statement(sql, self.catalog, self._footers, table_file)

    def run_plan(
        mut self, plan: ShellPlan, interrupt: Optional[SigintMark] = None
    ) raises ShellRefusal -> Table:
        """Run `plan` through libkomira's plan door and return its answer: a
        query's rows, or the one row, the BIGINT column `Count`, of a `COPY`
        or of a `CREATE TABLE AS`, whose file is then registered as its table.
        With `interrupt`, a SIGINT after that mark cancels the run (on a
        library of ABI 1.12 or later; a `SigintLatch` must be held).

        Raises:
            ShellRefusal with the library's step (`bind` for a write
            destination, `optimize`, `lower` or `execute`) and its message,
            `<step>: <reason>`; a cancelled run is `QUERY_CANCELLED`.
        """
        var answer: Table
        if interrupt and can_cancel(self._library):
            answer = stream_plan_run(
                self._library, self._context, plan.bytes, interrupt.value()
            )
        else:
            answer = stream_plan(self._library, self._context, plan.bytes)
        if plan.creates.byte_length() > 0:
            self._tables_created += 1
            _ = self.catalog.remove(plan.creates)
            try:
                register_parquet_table(self.catalog, plan.creates, plan.file, self._footers)
            except e:
                raise ShellRefusal.at_step(String(STEP_EXECUTE), String(e))
        return answer^

    def run(
        mut self, sql: String, interrupt: Optional[SigintMark] = None
    ) raises ShellRefusal -> Table:
        """Run the one statement `sql`: `plan_bytes`, then `run_plan`.

        Raises:
            ShellRefusal at the step that refused, with today's message.
        """
        var plan = self.plan_bytes(sql)
        return self.run_plan(plan, interrupt)
