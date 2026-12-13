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
# The footer reader is replaced when each statement starts, so the footers a
# statement binds with are read as the files are then, as the engine's own
# context does for each query; the door reads the footers again for lowering.

from arrow.table import Table
from parquet_footers.parquet_footers import ParquetFooters, register_parquet_table
from sql.sql_catalog import SqlCatalog

from ._libkomira import (
    Libkomira,
    SONAME,
    free_context,
    new_context,
    open_libkomira,
    stream_plan,
)
from .refusal import ShellRefusal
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

    def __deinit__(deinit self):
        free_context(self._library, self._context)

    def register_parquet(mut self, name: String, path: String) raises:
        """Register Parquet files `path` as table `name`, with the schema
        their own footers give (`parquet_footers.register_parquet_table`):
        `path` is a file, a glob or a directory, and Hive `key=value`
        directories become columns. Nothing is registered when a footer does
        not read.

        Raises:
            Error naming `path` when it is not readable flat Parquet, when no
            file matches or when the files' schemas differ.
        """
        register_parquet_table(self.catalog, name, path, self._footers)

    def plan_bytes(mut self, sql: String) raises ShellRefusal -> ShellPlan:
        """The plan bytes of the one statement `sql` against this shell's
        catalog (`statement.plan_statement`), with footers read afresh.
        Nothing runs."""
        self._footers = ParquetFooters()
        return plan_statement(sql, self.catalog, self._footers)

    def run_plan(self, plan: ShellPlan) raises ShellRefusal -> Table:
        """Run `plan` through libkomira's plan door and return its answer: a
        query's rows, or a `COPY`'s one row, the BIGINT column `Count`.

        Raises:
            ShellRefusal with the library's step (`bind` for a write
            destination, `optimize`, `lower` or `execute`) and its message,
            `<step>: <reason>`.
        """
        return stream_plan(self._library, self._context, plan.bytes)

    def run(mut self, sql: String) raises ShellRefusal -> Table:
        """Run the one statement `sql`: `plan_bytes`, then `run_plan`.

        Raises:
            ShellRefusal at the step that refused, with today's message.
        """
        var plan = self.plan_bytes(sql)
        return self.run_plan(plan)
