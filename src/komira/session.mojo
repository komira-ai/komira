"""`Session`: one engine in the shared library."""

from komira_error import KomiraError

from ._lib import (
    Library,
    SONAME,
    add_binding,
    check_option,
    free_context,
    new_context,
    open_library,
    run_sql,
)
from .files import Files
from .result import Result


struct Session(Movable):
    """One engine in libkomira: the tables bound to it and the queries run on
    it. Movable, not Copyable; dropping it frees the engine. Its calls take
    `mut self`, so one caller at a time uses a session, as the library
    requires. Two sessions share nothing."""

    var _lib: Library
    var _ctx: Int

    def __init__(out self, threads: Optional[Int] = None, memory_limit: Optional[Int] = None) raises KomiraError:
        """A new engine. `threads` is its number of workers and `memory_limit`
        its memory budget in bytes; none means the host's own value, and a
        value below 1 is refused (ARGUMENT_INVALID). The library is opened by
        name from the loader's search path the first time and checked (the
        CPU, its ABI version, its calls). An engine that does not start is
        CONTEXT_NOT_CREATED."""
        var t = check_option("threads", threads)
        var m = check_option("memory_limit", memory_limit)
        var lib = open_library(String(SONAME))
        var ctx = new_context(lib, t, m)
        self._lib = lib^
        self._ctx = ctx

    def __deinit__(deinit self):
        free_context(self._lib, self._ctx)

    def add_sql_binding(mut self, name: String, source: Files) raises KomiraError:
        """Makes `name` a table of later `sql` calls, reading `source`. Binding a
        name again replaces it. The library reads the files' footers now, and
        refuses a source it cannot read, at stage BIND."""
        add_binding(self._lib, self._ctx, name, source._wire())

    def sql(mut self, query: String) raises KomiraError -> Result:
        """Runs the one SQL statement `query` and returns its answer. A refusal
        is raised as a KomiraError whose stage says where it failed."""
        return Result(run_sql(self._lib, self._ctx, query))
