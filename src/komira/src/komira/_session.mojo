"""`Session`: one engine in the shared library, private to the package: each
`collect` and each sink opens one of its own and runs its plan in it."""

from komira_error import KomiraError

from ._lib import (
    Library,
    SONAME,
    check_option,
    free_context,
    new_context,
    open_library,
)


struct Session(Movable):
    """One engine in libkomira, the context a frame's plan runs in. Movable,
    not Copyable; dropping it frees the engine. Two sessions share nothing."""

    var _lib: Library
    var _ctx: Int
    var _sources: Int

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
        self._sources = 0

    def __init__(out self, *, var lib: Library, ctx: Int):
        """The engine `ctx`, made in `lib` by the caller, which this Session
        now owns and frees."""
        self._lib = lib^
        self._ctx = ctx
        self._sources = 0

    def _next_source_name(mut self) -> String:
        """The name the next `files` source of a frame is bound as on this
        session: `#frame-source-1`, `#frame-source-2`, and so on."""
        self._sources += 1
        return String("#frame-source-") + String(self._sources)

    def __deinit__(deinit self):
        free_context(self._lib, self._ctx)
