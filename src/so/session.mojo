"""The state behind a context handle."""

from db_source_mysql import mysql_query_resolver, mysql_table_resolver
from db_source_postgres import postgres_query_resolver, postgres_table_resolver
from db_source_sqlite.sqlite_scan_kind import (
    SQLITE_BUSY_TIMEOUT_MS,
    sqlite_query_resolver,
    sqlite_table_resolver,
)
from sdk_exec.engine_context import EngineContext
from sdk_exec.engine_database import EngineDatabaseRuntime
from sdk_exec.engine_options import EngineOptions
from sdk_exec.engine_plan import (
    STEP_BIND,
    STEP_EXECUTE,
    STEP_LOWER,
    STEP_OPTIMIZE,
)

from std.memory import ArcPointer

from udf_host.runtime import UdfRuntime

from .bound_store import BoundSources, BoundStores
from .credentials import SessionCredentials
from .session_logins import SessionLogins
from .status import (
    KOMIRA_ERR_ENGINE,
    KOMIRA_ERR_TOO_LARGE,
    KOMIRA_MAX_INPUT_BYTES,
    KOMIRA_STEP_BIND,
    KOMIRA_STEP_EXECUTE,
    KOMIRA_STEP_LOWER,
    KOMIRA_STEP_NONE,
    KOMIRA_STEP_OPTIMIZE,
    KOMIRA_STEP_PARSE,
)

# The step name of a refusal made before a plan exists (`KOMIRA_STEP_PARSE`): the engine's own
# steps are the `STEP_*` of `sdk_exec.engine_plan`, and none of them is this one.
comptime _STEP_PARSE = "parse"


def step_number(name: String) -> Int32:
    """The `KOMIRA_STEP_*` number of the step `name` (`parse`, `bind`,
    `optimize`, `lower` or `execute`); `KOMIRA_STEP_NONE` for any other
    text."""
    if name == _STEP_PARSE:
        return KOMIRA_STEP_PARSE
    if name == STEP_BIND:
        return KOMIRA_STEP_BIND
    if name == STEP_OPTIMIZE:
        return KOMIRA_STEP_OPTIMIZE
    if name == STEP_LOWER:
        return KOMIRA_STEP_LOWER
    if name == STEP_EXECUTE:
        return KOMIRA_STEP_EXECUTE
    return KOMIRA_STEP_NONE


def _is_upper(b: UInt8) -> Bool:
    return b >= 65 and b <= 90


def _is_upper_or_digit(b: UInt8) -> Bool:
    return _is_upper(b) or (b >= 48 and b <= 57)


def _upper_word_prefix(reason: String) -> String:
    """The leading token of `reason` that matches
    `[A-Z][A-Z0-9]*(_[A-Z0-9]+)+` and is followed by `: `; empty when the text
    does not start with one."""
    var bytes = reason.as_bytes()
    var n = len(bytes)
    if n == 0 or not _is_upper(bytes[0]):
        return String()
    var i = 1
    while i < n and _is_upper_or_digit(bytes[i]):
        i += 1
    var groups = 0
    while i + 1 < n and bytes[i] == 95 and _is_upper_or_digit(bytes[i + 1]):
        i += 2
        while i < n and _is_upper_or_digit(bytes[i]):
            i += 1
        groups += 1
    if groups == 0 or i + 1 >= n or bytes[i] != 58 or bytes[i + 1] != 32:
        return String()
    return String(reason[byte=0:i])


def error_code(reason: String) -> String:
    """The named code of an error whose reason is `reason`; empty when it has
    none.

    The three messages the file-source readers (`read_csv`, `read_json`,
    `read_orc` bindings) raise map to `SQL_SYNTAX_ERROR` (`SQL syntax error:
    `), `SQL_BIND_ERROR` (`SQL bind error: `) and `SQL_NOT_SUPPORTED` (`SQL not
    supported: `). Any other reason that starts with an upper-case
    word of two or more underscore-joined parts followed by `: `
    (`LOWERING_WINDOW_UNSERVED: ...`) has that word as its code. Anything else
    (`[Processor] ...`, `ERR: x`, a text with no prefix) has no code, with
    one exception: a sink's memory refusal, which the worker runtime wraps as
    `[Processor] MEMORY_BUDGET_EXCEEDED: ...`, has the code
    `MEMORY_BUDGET_EXCEEDED`.
    """
    var wrapped = "[Processor] MEMORY_BUDGET_EXCEEDED: "
    if reason.startswith(wrapped):
        return String("MEMORY_BUDGET_EXCEEDED")
    if reason.startswith("SQL syntax error: "):
        return String("SQL_SYNTAX_ERROR")
    if reason.startswith("SQL bind error: "):
        return String("SQL_BIND_ERROR")
    if reason.startswith("SQL not supported: "):
        return String("SQL_NOT_SUPPORTED")
    return _upper_word_prefix(reason)


struct Session(Movable):
    """What `komira_ctx_new` (and `komira_ctx_new_with_options`) creates: the last error (its text, step and
    code), the engine (`sdk_exec`'s `EngineContext`) its plans run against, the
    sources bound on it, the credentials defined on it, and the object stores
    its bound sources read.

    The C surface owns a `Session` through an `OwnedPointer` and lends it to
    each call; it is destroyed by `komira_ctx_free`, which stops the engine's
    workers.
    """

    var _last_error: String
    var _last_error_step: Int32
    var _last_error_code: String
    var engine: EngineContext
    """The session's engine: its workers are started when the session is
    created."""
    var bound_sources: BoundSources
    """The Parquet sources bound on this session (`bind_source`), looked up by
    name without regard to case."""
    var credentials: SessionCredentials
    """The credentials defined on this session (`komira_credential_add`,
    `_set`, `_seal`), by name; their values are wiped when the session is
    dropped."""
    var udf_runtime: Optional[ArcPointer[UdfRuntime]]
    """The UDF runtime a plan's UDFs run on (`komira_udf_runtime_set`); none
    until one is set. Shut down when the last run holding it ends after the
    session is dropped."""
    var bound_stores: BoundStores
    """The object store each source bound to an `s3://`, `az://` or `gs://`
    location reads (`bind_source`): the bucket, the credential's name and
    the settings, never a value."""

    def __init__(out self, options: EngineOptions = EngineOptions()) raises:
        """A session with no error, no bound source and no credential, over an engine
        started with `options` (by default the host profile's own worker
        count and memory budget, which is what `komira_ctx_new` uses).

        Raises:
            Error with the engine's message when the engine does not start:
            `options` is refused (`ENGINE_OPTIONS_INVALID`), or the host probe
            or the worker start fails.
        """
        self._last_error = String()
        self._last_error_step = KOMIRA_STEP_NONE
        self._last_error_code = String()
        var credentials = SessionCredentials()
        var logins = SessionLogins(credentials)
        self.engine = EngineContext(options)
        self.bound_sources = BoundSources()
        # A Postgres scan reads its splits on at most as many connections as
        # the engine has workers (and never more than the kind's cap of 8),
        # on the reactor of the engine's database runtime, which the engine
        # passes to each call.
        # A MySQL scan is one split on one connection, on the same reactor.
        var workers = self.engine.host_profile.thread_count
        self.engine.register_scan_kind(mysql_query_resolver(logins.copy()))
        self.engine.register_scan_kind(mysql_table_resolver(logins.copy()))
        self.engine.register_scan_kind(
            postgres_query_resolver[SessionLogins, EngineDatabaseRuntime](
                logins.copy(), workers
            )
        )
        self.engine.register_scan_kind(
            postgres_table_resolver[SessionLogins, EngineDatabaseRuntime](
                logins^, workers
            )
        )
        self.engine.register_scan_kind(
            sqlite_table_resolver(SQLITE_BUSY_TIMEOUT_MS)
        )
        self.engine.register_scan_kind(
            sqlite_query_resolver(SQLITE_BUSY_TIMEOUT_MS)
        )
        self.credentials = credentials^
        self.bound_stores = BoundStores()
        self.udf_runtime = None

    def set_error(mut self, var message: String, step: Int32 = KOMIRA_STEP_NONE):
        """Replace the last error with `message`, at `step`; its code is
        `error_code(message)`."""
        self._last_error_code = error_code(message)
        self._last_error_step = step
        self._last_error = message^

    def set_refusal(mut self, step: String, var reason: String):
        """Replace the last error with an engine refusal: the text is
        `<step>: <reason>`, the step is `step_number(step)` and the code is
        `error_code(reason)`."""
        self._last_error_code = error_code(reason)
        self._last_error_step = step_number(step)
        self._last_error = step + ": " + reason

    def refuse_at_bind(mut self, e: Error) -> Int32:
        """`KOMIRA_ERR_ENGINE`, with the text of `e` stored as the last error
        at step bind: how a C call answers a source or binding it cannot
        read."""
        self.set_error(String(e), KOMIRA_STEP_BIND)
        return KOMIRA_ERR_ENGINE

    def refuse_too_large(mut self, refusal: String) -> Int32:
        """`KOMIRA_ERR_TOO_LARGE`, with `<refusal> is above
        <KOMIRA_MAX_INPUT_BYTES> bytes` stored as the last error (no step)."""
        self.set_error(refusal + " is above " + String(KOMIRA_MAX_INPUT_BYTES) + " bytes")
        return KOMIRA_ERR_TOO_LARGE

    def clear_error(mut self):
        """Forget the last error, its step and its code."""
        self._last_error = String()
        self._last_error_step = KOMIRA_STEP_NONE
        self._last_error_code = String()

    def has_error(self) -> Bool:
        """Whether an error text is held."""
        return self._last_error.byte_length() > 0

    def last_error(self) -> String:
        """A copy of the last error text; empty when there is none."""
        return self._last_error.copy()

    def last_error_step(self) -> Int32:
        """The `KOMIRA_STEP_*` of the last error; `KOMIRA_STEP_NONE` when
        there is none or it has no step."""
        return self._last_error_step

    def last_error_code(self) -> String:
        """A copy of the last error's code; empty when there is none or it
        has no code."""
        return self._last_error_code.copy()


def session_options(
    worker_count: Int64, memory_budget_bytes: Int64
) -> EngineOptions:
    """The engine options of `komira_ctx_new_with_options(worker_count,
    memory_budget_bytes)`.

    In the C call an option is a plain `int64_t`, so absence has a value: 0
    is absent, and the engine then uses the host profile's own worker count
    or memory budget (what `komira_ctx_new` uses). Any other value is passed
    on as given, so the engine refuses a negative one
    (`ENGINE_OPTIONS_INVALID`) and accepts any positive one: there is no
    upper bound.
    """
    var options = EngineOptions()
    if worker_count != 0:
        options.worker_count = Int(worker_count)
    if memory_budget_bytes != 0:
        options.memory_budget_bytes = Int(memory_budget_bytes)
    return options^


def try_new_session(
    options: EngineOptions = EngineOptions(),
) -> Optional[Session]:
    """A new `Session` over an engine started with `options`, or None when
    the engine does not start; nothing raises.

    This is what `komira_ctx_new` and `komira_ctx_new_with_options` do
    before they hand the session out: a None becomes the NULL handle. The engine's message is dropped, because
    there is no context to hold it.
    """
    try:
        return Session(options)
    except:
        return None
