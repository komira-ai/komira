# =============================================================================
# FFI-BOUNDARY: the C ABI of libkomira, the one file of so that holds pointers.
# =============================================================================
# The `@export abi("C")` functions are the library's whole surface. `//src/so:komira_abi` makes
# their prototypes, komira.h, from the golden `abi/komira.tsv` (one row per export, with its types
# and the version that added it), and builds only while they are exactly the golden's rows.
#
# Ownership. `komira_ctx_new` (and `_with_options`) puts a `Session` in an `OwnedPointer`,
# relinquishes its free (`unsafe_leak`) and hands the address out as `void *`, or NULL, allocating
# nothing, when the engine does not start; `komira_ctx_free` rebuilds that `OwnedPointer` and
# destroys the session. A run handle (`komira_run_new`) is a `RunControl` held the same way until
# `komira_run_free`, which comes only once no call given it runs. Freeing twice or using a handle
# after its free is undefined, as for `free(3)`; freeing NULL does nothing. A run handle is used
# from two threads at once: `komira_run_cancel` and `komira_run_progress` touch only atomic cells
# and the token's shared slot (written before the flag), and a `_run` call works on a second
# handle of its own (`share`), so the caller's `RunControl` is never written while another thread
# reads it. A `struct ArrowArrayStream` filled on `KOMIRA_OK` is the caller's to release once; its
# callbacks are this library's code. `komira_register_arrow_stream` releases the caller's stream
# once before it returns. Every other pointer is the caller's, read or written during the call
# and kept by none.
#
# The status codes, the last error, string and byte inputs (UTF-8, `KOMIRA_MAX_INPUT_BYTES`), the
# session options, the two-call protocol, cancel and progress and the credentials: src/so/README.md.
#
# Pointer types. Only the `comptime` aliases below name a wildcard origin: a `void *` that lives
# in the host between calls has no Mojo origin, and the Mojo side takes none except through them.
# =============================================================================

from std.memory import OwnedPointer, unsafe_memcpy

from arrow_ipc.c_data_stream import CArrowArrayStream, build_record_batch_stream, consumer_release_c_stream
from arrow_ipc.c_stream_table import drain_record_batch_stream_table

from so.bindings import add_sql_binding, plan_bound_sources
from so.session import Session, session_options, try_new_session
from so.udf_runtime import set_udf_runtime
from sdk_exec.run_control import RunControl
from so.sources import (
    arrow_binding_bytes,
    bound_source_bytes,
    check_table_name,
    csv_binding_bytes,
    is_cancelled_error,
    json_binding_bytes,
    orc_binding_bytes,
    parquet_schema_bytes,
    parquet_source_bytes,
    plan_render_text,
    plan_result,
    register_arrow,
    register_csv,
    register_json,
    register_parquet,
    sql_result,
)
from so.status import (
    KOMIRA_ERR_CANCELLED,
    KOMIRA_ERR_ENGINE,
    KOMIRA_ERR_NULL_ARG,
    KOMIRA_ERR_NULL_CTX,
    KOMIRA_ERR_TOO_LARGE,
    KOMIRA_MAX_INPUT_BYTES,
    KOMIRA_OK,
    KOMIRA_STEP_BIND,
    KOMIRA_STEP_NONE,
    abi_version,
    buffer_status,
    input_length_status,
)

# `Handle`, `CStr`, `ConstBytes` and `ArrowStream` are the names the ABI golden (abi/komira.tsv)
# knows: the header spells them `komira_handle`, `const char *`, `const uint8_t *` and `struct
# ArrowArrayStream *`, and the golden check refuses a `CStr` or `ConstBytes` that is not a pointer
# to `UInt8`, and an `ArrowStream` that is not a pointer to `CArrowArrayStream`, the Mojo struct of
# the Arrow C stream's layout. The exported signatures spell every other pointer in full.
# SAFETY: `void *`, the context handle: an address returned by `komira_ctx_new`, valid until
# `komira_ctx_free`; and the run handle, returned by `komira_run_new`, valid until
# `komira_run_free`. The golden knows one opaque handle type, so both are `komira_handle`.
comptime Handle = UnsafePointer[NoneType, MutUntrackedOrigin]
# SAFETY: `uint8_t *`, a caller-owned output buffer with its capacity beside it.
comptime _Bytes = UnsafePointer[UInt8, MutUntrackedOrigin]
# SAFETY: `uint64_t *`, one caller-owned output slot.
comptime _Len = UnsafePointer[UInt64, MutUntrackedOrigin]
# SAFETY: `const char *`, a NUL-terminated string the caller keeps alive for the call; it is
# copied into a `String` before any use.
comptime CStr = UnsafePointer[UInt8, MutUntrackedOrigin]
# SAFETY: `const uint8_t *`, the bytes of `komira_plan_render`, `komira_plan_stream` (and `_run`),
# `komira_bind_source`, `komira_add_sql_binding` and `komira_credential_set`: read for their length, copied whole.
comptime ConstBytes = UnsafePointer[UInt8, MutUntrackedOrigin]
# SAFETY: `struct ArrowArrayStream *`, a stream the caller allocated. As an output
# (`komira_sql_stream`, `komira_plan_stream`, their `_run` forms) it is never read, written once,
# whole, only on `KOMIRA_OK`; then the caller owns what it holds. As
# `komira_register_arrow_stream`'s input it is the caller's live stream, drained and released
# during the call and kept nowhere.
comptime ArrowStream = UnsafePointer[CArrowArrayStream, MutUntrackedOrigin]


@always_inline
def _null_handle() -> Handle:
    """The NULL context handle, what `komira_ctx_new` returns on failure."""
    # SAFETY: the stdlib has no null pointer constructor and the tree bans `unsafe_from_address=`.
    # `Optional[UnsafePointer[...]]` is layout-compatible with the bare pointer and `None` is the
    # all-zero bit pattern, so reading the `None` slot as a `Handle` gives NULL. The origin is the
    # handle's own (`MutUntrackedOrigin`, the host's `void *`); the value is only returned to the
    # caller and never dereferenced.
    var none: Optional[Handle] = None
    return UnsafePointer(to=none).bitcast[Handle]()[]


@always_inline
def _session(ctx: Handle) -> UnsafePointer[Session, MutUntrackedOrigin]:
    """The session behind a non-NULL handle."""
    # SAFETY: `ctx` was returned by `komira_ctx_new` and has not been passed to `komira_ctx_free`
    # (the handle's contract); every caller tests for NULL first. The slot holds one live `Session`.
    return ctx.bitcast[Session]()


@export
def komira_abi_version() abi("C") -> Int32:
    """The ABI version as `major * 1000 + minor`. Never fails."""
    return abi_version()


@export
def komira_ctx_new() abi("C") -> Handle:
    """Create a session and return its handle. The caller frees it with
    `komira_ctx_free`. NULL when the session's engine does not start."""
    return _leak_session(try_new_session())


@export
def komira_ctx_new_with_options(
    worker_count: Int64, memory_budget_bytes: Int64
) abi("C") -> Handle:
    """A session whose engine runs `worker_count` workers within `memory_budget_bytes` (0 for
    either: the host's own value), freed with `komira_ctx_free`; NULL when the engine does not
    start (a negative value, a host it cannot start on). A query whose sinks need more than the
    budget is refused at step `execute`, naming the sink and the budget."""
    return _leak_session(try_new_session(session_options(worker_count, memory_budget_bytes)))


def _leak_session(var session: Optional[Session]) -> Handle:
    """Move `session` to the heap and hand its address out as a handle; NULL for None."""
    if not session:
        return _null_handle()
    var owned = OwnedPointer[Session](session.take())
    # SAFETY: `unsafe_leak` relinquishes the OwnedPointer's free, so the only owner of the
    # allocation from here on is whoever holds the returned address; `komira_ctx_free` rebuilds
    # the single OwnedPointer over it.
    return owned^.unsafe_take_allocation().unsafe_leak().bitcast[NoneType]().unsafe_origin_cast[
        MutUntrackedOrigin
    ]()


@export
def komira_ctx_free(ctx: Handle) abi("C"):
    """Destroy a session created by `komira_ctx_new`. NULL does nothing."""
    if Int(ctx) == 0:
        return
    # SAFETY: `ctx` is the allocation `komira_ctx_new` leaked from its OwnedPointer and nothing
    # else owns it, so this OwnedPointer is the single owner: it moves the session out and frees
    # the slot once.
    var owned = OwnedPointer[Session](unsafe_from_raw_pointer=_session(ctx))
    var session = owned^.into_inner()
    _ = session^


def _copy_error_field(
    session: UnsafePointer[Session, MutUntrackedOrigin],
    call: String,
    text: String,
    out_buf: _Bytes,
    out_cap: UInt64,
    out_len: _Len,
) -> Int32:
    """Writes `text` (the error's text or code) by the two-call protocol
    (`_emit`); a NULL argument is refused in the name of the export `call`."""
    if Int(out_len) == 0:
        session[].set_error(call + String(": out_len is NULL"))
        return KOMIRA_ERR_NULL_ARG
    return _emit(session, text.as_bytes(), out_buf, out_cap, out_len, call + String(": "))


@export
def komira_last_error(
    ctx: Handle, out_buf: UnsafePointer[UInt8, MutUntrackedOrigin], out_cap: UInt64,
    out_len: UnsafePointer[UInt64, MutUntrackedOrigin],
) abi("C") -> Int32:
    """Copy the session's last error text into `out_buf` (two-call protocol): -1 NULL `ctx`, -2
    NULL `out_len` (or `out_buf` when there is text), -4 with `*out_len` set when `out_cap` is
    below the length, else 0. A fresh session's text is empty."""
    if Int(ctx) == 0:
        return KOMIRA_ERR_NULL_CTX
    var session = _session(ctx)
    var text = session[].last_error()
    return _copy_error_field(session, "komira_last_error", text, out_buf, out_cap, out_len)


@export
def komira_last_error_code(
    ctx: Handle, out_buf: UnsafePointer[UInt8, MutUntrackedOrigin], out_cap: UInt64,
    out_len: UnsafePointer[UInt64, MutUntrackedOrigin],
) abi("C") -> Int32:
    """Copy the last error's code (`SQL_SYNTAX_ERROR`; empty when it has
    none) into `out_buf`, as `komira_last_error` copies the text."""
    if Int(ctx) == 0:
        return KOMIRA_ERR_NULL_CTX
    var session = _session(ctx)
    var code = session[].last_error_code()
    return _copy_error_field(session, "komira_last_error_code", code, out_buf, out_cap, out_len)


@export
def komira_last_error_step(ctx: Handle) abi("C") -> Int32:
    """The `KOMIRA_STEP_*` of the last error; `KOMIRA_STEP_NONE` for a NULL
    `ctx`, no error, or an error with no step. Never fails or clears."""
    if Int(ctx) == 0:
        return KOMIRA_STEP_NONE
    return _session(ctx)[].last_error_step()


def _c_string(text: CStr) raises -> String:
    """A copy of the NUL-terminated string at `text`; raises if the bytes are
    not valid UTF-8."""
    var bytes = List[UInt8]()
    var i = 0
    while True:
        # SAFETY: `text` is non-NULL (every caller tests first) and points at a
        # NUL-terminated string the caller keeps alive for the call; this reads
        # up to and including the terminator and keeps no reference.
        var b = text[i]
        if b == 0:
            break
        bytes.append(b)
        i += 1
    try:
        return String(from_utf8=Span(bytes))
    except:
        raise Error("a string argument is not valid UTF-8")


def _c_text_length(text: CStr) -> Optional[Int]:
    """The byte count of the NUL-terminated string at `text`, or None when
    none of its first `KOMIRA_MAX_INPUT_BYTES + 1` bytes is the NUL (a text
    longer than the bound). No byte past the NUL or past that bound is read."""
    var limit = Int(KOMIRA_MAX_INPUT_BYTES)
    var i = 0
    while i <= limit:
        # SAFETY: `text` is non-NULL (every caller tests first) and points at
        # a NUL-terminated string the caller keeps alive for the call; every
        # byte before its NUL is readable, and this stops at the NUL, so it
        # never reads past the string.
        if text[i] == 0:
            return i
        i += 1
    return None


def _copy_in(plan: _Bytes, plan_len: UInt64) -> List[UInt8]:
    """A copy of `plan[0..plan_len]` (plan or source bytes, a credential value or the
    SQL text before its NUL); `plan_len` is at most `KOMIRA_MAX_INPUT_BYTES` (the
    caller tests with `input_length_status` or `_c_text_length`)."""
    var n = Int(plan_len)
    var bytes = List[UInt8](length=n, fill=0)
    if n > 0:
        # SAFETY: `plan` is non-NULL (every caller tests first) and holds at
        # least `plan_len` readable bytes by the caller's contract; the copy
        # owns its bytes, so nothing downstream borrows caller memory.
        unsafe_memcpy(dest=bytes.unsafe_ptr(), src=plan, count=n)
    return bytes^


def _nulls(ctx: Handle, first: Int, second: Int, refusal: String, third: Int = 1) -> Int32:
    """`KOMIRA_ERR_NULL_CTX` for a NULL `ctx`; else the last error is cleared, and a NULL
    `first`, `second` or `third` (required pointers) is `KOMIRA_ERR_NULL_ARG` with `refusal`;
    else OK."""
    if Int(ctx) == 0:
        return KOMIRA_ERR_NULL_CTX
    var session = _session(ctx)
    session[].clear_error()
    if first == 0 or second == 0 or third == 0:
        session[].set_error(refusal)
        return KOMIRA_ERR_NULL_ARG
    return KOMIRA_OK


def _emit(
    session: UnsafePointer[Session, MutUntrackedOrigin],
    data: Span[UInt8, _],
    out_buf: _Bytes,
    out_cap: UInt64,
    out_len: _Len,
    refusal_prefix: String = String(),
) -> Int32:
    """The write half of the two-call protocol for the source, render and
    last-error calls: stores the byte count in `*out_len`, then returns
    `KOMIRA_ERR_BUFFER_TOO_SMALL` (writing nothing) when `out_cap` is below it. A
    NULL `out_buf` is refused only when there are bytes to write, with the last
    error `<refusal_prefix>out_buf is NULL`."""
    var n = len(data)
    # SAFETY: `out_len` is non-NULL (every caller tests first), a caller-owned slot.
    out_len[0] = UInt64(n)
    var status = buffer_status(n, out_cap)
    if status != KOMIRA_OK:
        return status
    if n == 0:
        return KOMIRA_OK
    if Int(out_buf) == 0:
        session[].set_error(refusal_prefix + String("out_buf is NULL"))
        return KOMIRA_ERR_NULL_ARG
    # SAFETY: `out_buf` holds at least `out_cap >= len(data)` bytes by the
    # caller's contract, just tested by `buffer_status`; `data` is alive for
    # the copy and does not overlap the caller's buffer.
    unsafe_memcpy(dest=out_buf, src=data.unsafe_ptr(), count=n)
    return KOMIRA_OK



def _path_bytes[describe: def (String) thin raises -> List[UInt8]](
    call: String, ctx: Handle, path: CStr, out_buf: _Bytes, out_cap: UInt64, out_len: _Len
) -> Int32:
    """The body of each export that writes what `describe` answers for the file at `path` (two-call
    protocol): NULL `ctx` -1, NULL `path` or `out_len` -2 in the name of `call`, a refusal -3 at
    step bind."""
    var refused = _nulls(ctx, Int(path), Int(out_len), call + ": path or out_len is NULL")
    if refused != KOMIRA_OK:
        return refused
    var session = _session(ctx)
    try:
        var bytes = describe(_c_string(path))
        return _emit(session, Span(bytes), out_buf, out_cap, out_len)
    except e:
        return session[].refuse_at_bind(e)


@export
def komira_register_parquet(ctx: Handle, name: CStr, path: CStr) abi("C") -> Int32:
    """Register the Parquet file at `path` under `name`, reading its footer now: a bad file is `KOMIRA_ERR_ENGINE`;
    NULL `ctx` is `KOMIRA_ERR_NULL_CTX`, NULL `name` or `path` `KOMIRA_ERR_NULL_ARG`."""
    var refused = _nulls(ctx, Int(name), Int(path), "komira_register_parquet: name or path is NULL")
    if refused != KOMIRA_OK:
        return refused
    var session = _session(ctx)
    try:
        register_parquet(session[], _c_string(name), _c_string(path))
        return KOMIRA_OK
    except e:
        return session[].refuse_at_bind(e)


@export
def komira_parquet_schema(
    ctx: Handle, path: CStr, out_buf: UnsafePointer[UInt8, MutUntrackedOrigin], out_cap: UInt64,
    out_len: UnsafePointer[UInt64, MutUntrackedOrigin],
) abi("C") -> Int32:
    """Write the Arrow schema of the Parquet file at `path` as `WireSchema` bytes (two-call protocol).
    NULL `ctx`: `KOMIRA_ERR_NULL_CTX`; NULL `path` or `out_len`: `KOMIRA_ERR_NULL_ARG`; an unreadable file:
    `KOMIRA_ERR_ENGINE`; `out_cap` below the length: `KOMIRA_ERR_BUFFER_TOO_SMALL` with `*out_len` set."""
    return _path_bytes[parquet_schema_bytes]("komira_parquet_schema", ctx, path, out_buf, out_cap, out_len)


@export
def komira_parquet_source(
    ctx: Handle,
    path: CStr,
    hive_partitioning: Int32,
    # SAFETY: the caller's buffer of `out_cap` writable bytes, alive for the call (`_emit`).
    out_buf: UnsafePointer[UInt8, MutUntrackedOrigin],
    out_cap: UInt64,
    # SAFETY: the caller's one `uint64_t` slot, alive for the call, written after `_nulls` refuses NULL.
    out_len: UnsafePointer[UInt64, MutUntrackedOrigin],
) abi("C") -> Int32:
    """Write the `WireParquetSource` of the Parquet files at `path` (a file, a glob or a directory),
    Hive columns as `hive_partitioning` (`KOMIRA_HIVE_*`) asks; errors as `komira_parquet_schema`."""
    var refused = _nulls(ctx, Int(path), Int(out_len), "komira_parquet_source: path or out_len is NULL")
    if refused != KOMIRA_OK:
        return refused
    var session = _session(ctx)
    try:
        var bytes = parquet_source_bytes(session[], _c_string(path), hive_partitioning)
        return _emit(session, Span(bytes), out_buf, out_cap, out_len)
    except e:
        return session[].refuse_at_bind(e)


def _csv_binding_call(
    ctx: Handle, op: String, path: CStr, delimiter: UInt8, has_header: Int32,
    all_varchar: Int32, skip: Int64, out_buf: _Bytes, out_cap: UInt64, out_len: _Len,
) -> Int32:
    """The body of both CSV binding exports; `op` names one in a NULL refusal."""
    var refused = _nulls(ctx, Int(path), Int(out_len), op + ": path or out_len is NULL")
    if refused != KOMIRA_OK:
        return refused
    var session = _session(ctx)
    try:
        var bytes = csv_binding_bytes(_c_string(path), delimiter, Int(has_header) != 0, Int(all_varchar) != 0, Int(skip))
        return _emit(session, Span(bytes), out_buf, out_cap, out_len)
    except e:
        return session[].refuse_at_bind(e)


@export
def komira_csv_binding(
    ctx: Handle, path: CStr, delimiter: UInt8, has_header: Int32, all_varchar: Int32,
    out_buf: UnsafePointer[UInt8, MutUntrackedOrigin], out_cap: UInt64,
    out_len: UnsafePointer[UInt64, MutUntrackedOrigin],
) abi("C") -> Int32:
    """Write the `WireScanBinding` of the CSV file at `path` (two-call protocol), its schema inferred from a bounded
    prefix (a compressed file is read whole); non-zero `has_header`, `all_varchar` are true; errors as `komira_parquet_schema`."""
    var op = "komira_csv_binding"
    return _csv_binding_call(ctx, op, path, delimiter, has_header, all_varchar, 0, out_buf, out_cap, out_len)


@export
def komira_csv_binding_with_skip(
    ctx: Handle, path: CStr, delimiter: UInt8, has_header: Int32, all_varchar: Int32,
    skip: Int64, out_buf: UnsafePointer[UInt8, MutUntrackedOrigin], out_cap: UInt64,
    out_len: UnsafePointer[UInt64, MutUntrackedOrigin],
) abi("C") -> Int32:
    """`komira_csv_binding` with the first `skip` lines skipped (ABI 1.17; 0 is the same). A negative
    `skip` (`CSV_SKIP_NEGATIVE`) or one leaving no line (`CSV_SKIP_PAST_END`): KOMIRA_ERR_ENGINE, bind."""
    var op = "komira_csv_binding_with_skip"
    return _csv_binding_call(ctx, op, path, delimiter, has_header, all_varchar, skip, out_buf, out_cap, out_len)


@export
def komira_json_binding(
    ctx: Handle, path: CStr, out_buf: UnsafePointer[UInt8, MutUntrackedOrigin], out_cap: UInt64,
    out_len: UnsafePointer[UInt64, MutUntrackedOrigin],
) abi("C") -> Int32:
    """Write the `WireScanBinding` of the JSON file at `path`, JSON Lines or one array of records
    (two-call protocol); errors as `komira_parquet_schema`."""
    return _path_bytes[json_binding_bytes]("komira_json_binding", ctx, path, out_buf, out_cap, out_len)


@export
def komira_arrow_binding(
    ctx: Handle,
    path: CStr,
    # SAFETY: the caller's buffer of `out_cap` writable bytes, alive for the call (`_emit`).
    out_buf: UnsafePointer[UInt8, MutUntrackedOrigin],
    out_cap: UInt64,
    # SAFETY: the caller's one `uint64_t` slot, alive for the call, written after `_nulls` refuses NULL.
    out_len: UnsafePointer[UInt64, MutUntrackedOrigin],
) abi("C") -> Int32:
    """Write the `WireScanBinding` of the Arrow IPC file (not a stream) at `path` (two-call
    protocol); errors are those of `komira_parquet_schema`."""
    return _path_bytes[arrow_binding_bytes]("komira_arrow_binding", ctx, path, out_buf, out_cap, out_len)


@export
def komira_orc_binding(
    ctx: Handle,
    path: CStr,
    # SAFETY: the caller's buffer of `out_cap` writable bytes, alive for the call (`_emit`).
    out_buf: UnsafePointer[UInt8, MutUntrackedOrigin],
    out_cap: UInt64,
    # SAFETY: the caller's one `uint64_t` slot, alive for the call, written after `_nulls` refuses NULL.
    out_len: UnsafePointer[UInt64, MutUntrackedOrigin],
) abi("C") -> Int32:
    """Write the `WireScanBinding` SQL's `read_orc` scans for the ORC file at `path` (two-call protocol)."""
    return _path_bytes[orc_binding_bytes]("komira_orc_binding", ctx, path, out_buf, out_cap, out_len)


@export
def komira_plan_render(
    ctx: Handle,
    plan: ConstBytes,
    plan_len: UInt64,
    out_buf: UnsafePointer[UInt8, MutUntrackedOrigin],
    out_cap: UInt64,
    out_len: UnsafePointer[UInt64, MutUntrackedOrigin],
) abi("C") -> Int32:
    """Decode the serialized plan `plan[0..plan_len]` and write its text (two-call protocol), UTF-8 and
    not NUL-terminated: the plan as authored before any optimizer rule, a bound scan printing its store;
    the plan is not run. -1 NULL `ctx`, -2 NULL `plan` or `out_len`, -5 `plan_len` above 64 MiB (checked
    before the plan is read), -3 a malformed or hostile plan or an unbound scan name (the decoder's)."""
    var refused = _nulls(ctx, Int(plan), Int(out_len), "komira_plan_render: plan or out_len is NULL")
    if refused != KOMIRA_OK:
        return refused
    var session = _session(ctx)
    if input_length_status(plan_len) != KOMIRA_OK:
        return session[].refuse_too_large("komira_plan_render: plan_len")
    try:
        var text = plan_render_text(_copy_in(plan, plan_len), plan_bound_sources(session[]))
        return _emit(session, text.as_bytes(), out_buf, out_cap, out_len)
    except e:
        session[].set_error(String(e))
        return KOMIRA_ERR_ENGINE


@export
def komira_credential_add(
    ctx: Handle,
    kind: Int32,
    name: CStr,
    # SAFETY: `int32_t *`, one caller-owned slot, written only on KOMIRA_OK.
    out_id: UnsafePointer[Int32, MutUntrackedOrigin],
) abi("C") -> Int32:
    """Open a definition of the credential `name` of kind `kind` (a
    `KOMIRA_CRED_*` constant) and store its id in `*out_id`.

    Returns `KOMIRA_ERR_NULL_CTX` for a NULL `ctx`, `KOMIRA_ERR_NULL_ARG` for a
    NULL `name` or `out_id`, and `KOMIRA_ERR_ENGINE` with a
    `CREDENTIALS_INVALID` last error for an unknown kind, a name outside the
    grammar, or `ambient` or `anonymous`. `*out_id` is written only on
    `KOMIRA_OK`.
    """
    var refused = _nulls(ctx, Int(name), Int(out_id), "komira_credential_add: name or out_id is NULL")
    if refused != KOMIRA_OK:
        return refused
    var session = _session(ctx)
    var text: String
    try:
        text = _c_string(name)
    except:
        session[].set_error(String("CREDENTIALS_INVALID: add credential: the name is not UTF-8"), KOMIRA_STEP_BIND)
        return KOMIRA_ERR_ENGINE
    try:
        var id = session[].credentials.add(kind, text)
        # SAFETY: `out_id` is non-NULL (tested above) and is one caller-owned
        # `int32_t` slot.
        out_id[0] = id
        return KOMIRA_OK
    except e:
        return session[].refuse_at_bind(e)


@export
def komira_credential_set(
    ctx: Handle,
    id: Int32,
    field: Int32,
    value: ConstBytes,
    value_len: UInt64,
) abi("C") -> Int32:
    """Set the field `field` (a `KOMIRA_FIELD_*` constant) of the open
    definition `id` to `value[0..value_len]`.

    The value is read in place and copied only once it is admitted, before
    the call returns; it is never echoed. Returns
    `KOMIRA_ERR_NULL_CTX` for a NULL `ctx`, `KOMIRA_ERR_NULL_ARG` for a NULL
    `value` with a non-zero `value_len`, `KOMIRA_ERR_TOO_LARGE` for a
    `value_len` above `KOMIRA_MAX_INPUT_BYTES` (nothing is read), and
    `KOMIRA_ERR_ENGINE` with a `CREDENTIALS_INVALID` last error when `id` is not
    open or the field or value does not fit the kind; that refusal discards
    the definition.
    """
    if Int(ctx) == 0:
        return KOMIRA_ERR_NULL_CTX
    var session = _session(ctx)
    session[].clear_error()
    if Int(value) == 0 and value_len != 0:
        session[].set_error(String("komira_credential_set: value is NULL and value_len is not 0"))
        return KOMIRA_ERR_NULL_ARG
    if input_length_status(value_len) != KOMIRA_OK:
        return session[].refuse_too_large("komira_credential_set: value_len")
    var n = Int(value_len)
    var empty = List[UInt8]()
    try:
        if n == 0:
            session[].credentials.set(id, field, Span(empty))
        else:
            # SAFETY: `value` is non-NULL (a NULL with a non-zero length is
            # refused above) and holds `value_len` readable bytes by the
            # caller's contract; `value_len` is at most KOMIRA_MAX_INPUT_BYTES.
            # The span is read during this call only: `set` copies what it
            # keeps, and nothing holds the span after it returns.
            session[].credentials.set(
                id, field, Span[UInt8, MutUntrackedOrigin](unsafe_ptr=value, length=n)
            )
        return KOMIRA_OK
    except e:
        return session[].refuse_at_bind(e)


@export
def komira_credential_seal(ctx: Handle, id: Int32, scope: Int32) abi("C") -> Int32:
    """Seal the open definition `id` in `scope` (`KOMIRA_BIND_SESSION`): it
    becomes the session's value of its name, and `id` is closed.

    Returns `KOMIRA_ERR_NULL_CTX` for a NULL `ctx` and `KOMIRA_ERR_ENGINE` with
    a `CREDENTIALS_INVALID` last error when `id` is not open, `scope` is not
    `KOMIRA_BIND_SESSION`, or a field the kind needs is not set (the error
    names the field); that refusal discards the definition.
    """
    if Int(ctx) == 0:
        return KOMIRA_ERR_NULL_CTX
    var session = _session(ctx)
    session[].clear_error()
    try:
        session[].credentials.seal(id, scope)
        return KOMIRA_OK
    except e:
        return session[].refuse_at_bind(e)


def _sql_stream(
    session: UnsafePointer[Session, MutUntrackedOrigin],
    call: String,
    sql: CStr,
    control: RunControl,
    out_stream: ArrowStream,
) -> Int32:
    """What `komira_sql_stream` and `komira_sql_stream_run` do once the
    context, and the run handle of the second, are known to be non-NULL:
    bound and copy the SQL text, run it under `control` and write the stream.
    `call` names the export in its own refusals. A run that `control`'s cancel
    stopped is `KOMIRA_ERR_CANCELLED`, every other refusal of the engine
    `KOMIRA_ERR_ENGINE`."""
    var n = _c_text_length(sql)
    if not n:
        session[].set_error(call + ": sql is above " + String(KOMIRA_MAX_INPUT_BYTES) + " bytes")
        return KOMIRA_ERR_TOO_LARGE
    var bytes = _copy_in(sql, UInt64(n.value()))
    var text: String
    try:
        text = String(from_utf8=Span(bytes))
    except:
        session[].set_error(call + String(": the SQL text is not valid UTF-8"))
        return KOMIRA_ERR_ENGINE
    try:
        var result = sql_result(session[], text, control)
        # Nothing is written to `*out_stream` before this call, and it writes the
        # stream whole once its own checks have passed.
        build_record_batch_stream(result.take_batches(), result.take_schema(), out_stream)
        return KOMIRA_OK
    except e:
        var message = String(e)
        var status = KOMIRA_ERR_CANCELLED if is_cancelled_error(message) else KOMIRA_ERR_ENGINE
        # `sql_result` records an engine refusal with its step and code; one
        # with nothing held is the export check's, with neither.
        if not session[].has_error():
            session[].set_error(message^)
        return status


@export
def komira_sql_stream(ctx: Handle, sql: CStr, out_stream: ArrowStream) abi("C") -> Int32:
    """Run the SQL statement `sql` on the session and fill the caller's `struct ArrowArrayStream` at
    `out_stream` with its answer. The statement reads the tables registered on the session; a `COPY ... TO` a
    local file answers one row, the BIGINT `Count`. The answer is computed before the call returns.
    `*out_stream` is written only on `KOMIRA_OK`, and the caller then owns the stream and releases it once; it
    needs neither the session nor the handle, so `komira_ctx_free` may come first. Returns `KOMIRA_ERR_NULL_CTX`
    for a NULL `ctx`, `KOMIRA_ERR_NULL_ARG` for a NULL `sql` or `out_stream`, `KOMIRA_ERR_TOO_LARGE` for a text
    whose NUL is not among its first `KOMIRA_MAX_INPUT_BYTES + 1` bytes (nothing past that is read), and
    `KOMIRA_ERR_ENGINE` for a text that is not UTF-8 and for every engine refusal, with the last error `<step>:
    <reason>` (`parse`, `bind`, `optimize`, `lower` or `execute`; for `parse`, `<reason> at line <L>, column
    <C>`, both from 1, where the text stopped parsing) or the export's error naming a column the stream cannot
    carry. The session stays usable after any refusal. Nothing can cancel the run: `komira_sql_stream_run` is
    the call that takes a run handle."""
    var refused = _nulls(ctx, Int(sql), Int(out_stream), "komira_sql_stream: sql or out is NULL")
    if refused != KOMIRA_OK:
        return refused
    var session = _session(ctx)
    return _sql_stream(
        session, String("komira_sql_stream"), sql, RunControl(), out_stream
    )


@always_inline
def _run(run: Handle) -> UnsafePointer[RunControl, MutUntrackedOrigin]:
    """The run control behind a non-NULL run handle."""
    # SAFETY: `run` was returned by `komira_run_new` and has not been passed to `komira_run_free`
    # (the handle's contract); every caller tests for NULL first. The slot holds one live
    # `RunControl`.
    return run.bitcast[RunControl]()


@export
def komira_run_new() abi("C") -> Handle:
    """Create a run handle: an uncancelled cancel token and a progress counter at
    0 of 0 segments. The caller frees it with `komira_run_free`. Never NULL."""
    var owned = OwnedPointer[RunControl](RunControl())
    # SAFETY: `unsafe_leak` relinquishes the OwnedPointer's free, so the only owner of the
    # allocation from here on is whoever holds the returned address; `komira_run_free` rebuilds
    # the single OwnedPointer over it.
    return owned^.unsafe_take_allocation().unsafe_leak().bitcast[NoneType]().unsafe_origin_cast[
        MutUntrackedOrigin
    ]()


@export
def komira_run_free(run: Handle) abi("C"):
    """Destroy a run handle from `komira_run_new`. NULL does nothing. No call
    given the handle may still be running."""
    if Int(run) == 0:
        return
    # SAFETY: `run` is the allocation `komira_run_new` leaked from its OwnedPointer and nothing
    # else owns it (a run given the handle holds its own clone of the token and counts, and has
    # returned), so this OwnedPointer is the single owner: it moves the control out and frees the
    # slot once.
    var owned = OwnedPointer[RunControl](unsafe_from_raw_pointer=_run(run))
    var control = owned^.into_inner()
    _ = control^


@export
def komira_run_cancel(run: Handle) abi("C") -> Int32:
    """Cancel every run given `run`, the one in flight and every later one.
    Callable from any thread, while a call given `run` is running on
    another; a second cancel does nothing. Returns `KOMIRA_ERR_NULL_ARG` for a
    NULL `run` and `KOMIRA_OK` otherwise; it touches no context."""
    if Int(run) == 0:
        return KOMIRA_ERR_NULL_ARG
    # SAFETY: `run` is a live run handle (tested non-NULL; the caller frees it only after every
    # call given it returned). `cancel` writes only through the token's shared slot, claimed by an
    # atomic cell so that one caller writes, and reads no field another thread writes.
    _run(run)[].cancel()
    return KOMIRA_OK


@export
def komira_run_progress(
    run: Handle,
    # SAFETY: `uint64_t *`, one caller-owned slot each, written only on
    # KOMIRA_OK.
    out_done: UnsafePointer[UInt64, MutUntrackedOrigin],
    out_total: UnsafePointer[UInt64, MutUntrackedOrigin],
) abi("C") -> Int32:
    """Store in `*out_done` the segments finished, and in `*out_total` the
    segments counted, by the runs given `run`. Callable from any thread,
    while a call given `run` is running on another. Both only grow, and
    `*out_done` is at most `*out_total`. Returns `KOMIRA_ERR_NULL_ARG` for a
    NULL `run`, `out_done` or `out_total` (nothing written) and `KOMIRA_OK`
    otherwise; it touches no context."""
    if Int(run) == 0 or Int(out_done) == 0 or Int(out_total) == 0:
        return KOMIRA_ERR_NULL_ARG
    # SAFETY: `run` is a live run handle (tested non-NULL); `snapshot` only
    # loads two atomic cells.
    var reading = _run(run)[].snapshot()
    # SAFETY: `out_done` and `out_total` are non-NULL (tested above) and are
    # caller-owned slots.
    out_done[0] = UInt64(reading.done)
    out_total[0] = UInt64(reading.total)
    return KOMIRA_OK


@export
def komira_sql_stream_run(
    ctx: Handle, sql: CStr, run: Handle, out_stream: ArrowStream
) abi("C") -> Int32:
    """`komira_sql_stream` under the run handle `run`: a `komira_run_cancel` of it, from another thread, stops
    the run at its next check (before each segment of the plan, and at each morsel boundary inside one), and the
    run counts its segments into the handle's progress. Returns what `komira_sql_stream` returns, and
    `KOMIRA_ERR_NULL_ARG` for a NULL `run` too, and `KOMIRA_ERR_CANCELLED` when the run is refused at step
    `execute` with `run` cancelled, `*out_stream` untouched and the last error `QUERY_CANCELLED: execute:
    <reason>`. A cancel that comes after the run's last check leaves the answer standing (`KOMIRA_OK`); a
    statement refused before its plan runs keeps its own refusal. The session stays usable after a cancel. `run`
    stays the caller's: it is not freed, and it may be given to later calls, which a cancelled handle refuses
    too."""
    if Int(ctx) == 0:
        return KOMIRA_ERR_NULL_CTX
    var session = _session(ctx)
    session[].clear_error()
    if Int(sql) == 0 or Int(run) == 0 or Int(out_stream) == 0:
        session[].set_error(String("komira_sql_stream_run: sql, run or out is NULL"))
        return KOMIRA_ERR_NULL_ARG
    # SAFETY: `run` is a live run handle (tested non-NULL). The run works on a
    # second handle of its own (`share`), so nothing here reads the caller's
    # `RunControl` while another thread cancels through it.
    var control = _run(run)[].share()
    return _sql_stream(
        session, String("komira_sql_stream_run"), sql, control, out_stream
    )


@export
def komira_register_csv(
    ctx: Handle,
    name: CStr,
    path: CStr,
    delimiter: UInt8,
    has_header: Int32,
    all_varchar: Int32,
) abi("C") -> Int32:
    """Register the CSV file at `path`, or every file the glob pattern `path`
    matches, in the session as the table `name`.

    The table is what `read_csv` reads for the same path and dialect: its
    schema is inferred here from a bounded prefix of each uncompressed file (a
    compressed file is read whole) and merged across the files, and every
    later query reads the files at that schema. `has_header` and `all_varchar` are `int32_t`; any non-zero
    value is true. Returns `KOMIRA_ERR_NULL_CTX` for a NULL `ctx`,
    `KOMIRA_ERR_NULL_ARG` for a NULL `name` or `path`, and `KOMIRA_ERR_ENGINE`
    with a last error for a file that cannot be read or inferred, a pattern
    that matches no file (`CSV_GLOB_NO_MATCH`), files whose columns differ
    (`CSV_FILES_SCHEMA_MISMATCH`), an empty
    name (`TABLE_NAME_EMPTY`) and a name the session already holds
    (`TABLE_ALREADY_REGISTERED`); nothing is registered then.
    """
    var refused = _nulls(ctx, Int(name), Int(path), "komira_register_csv: name or path is NULL")
    if refused != KOMIRA_OK:
        return refused
    var session = _session(ctx)
    try:
        register_csv(
            session[],
            _c_string(name),
            _c_string(path),
            delimiter,
            Int(has_header) != 0,
            Int(all_varchar) != 0,
        )
        return KOMIRA_OK
    except e:
        return session[].refuse_at_bind(e)


@export
def komira_register_json(ctx: Handle, name: CStr, path: CStr) abi("C") -> Int32:
    """Register the JSON file at `path` (JSON Lines or one array of records), or every file the
    glob pattern `path` matches, in the session as the table `name`.

    The table is what `read_json` reads for the same path: its schema is
    inferred here from the leading records of each file, with the keys of all
    of them. Errors are those of `komira_register_csv`, with
    `JSON_GLOB_NO_MATCH` and `JSON_FILES_SCHEMA_MISMATCH` (a key two files
    type apart).
    """
    var refused = _nulls(ctx, Int(name), Int(path), "komira_register_json: name or path is NULL")
    if refused != KOMIRA_OK:
        return refused
    var session = _session(ctx)
    try:
        register_json(session[], _c_string(name), _c_string(path))
        return KOMIRA_OK
    except e:
        return session[].refuse_at_bind(e)


def _plan_stream(
    # SAFETY: the live Session of a non-NULL `komira_ctx_new` handle the export just tested; the
    # caller uses a context on one thread and frees it only after this call returns.
    session: UnsafePointer[Session, MutUntrackedOrigin],
    call: String,
    plan: ConstBytes,
    plan_len: UInt64,
    control: RunControl,
    out_stream: ArrowStream,
) -> Int32:
    """`_sql_stream`'s twin for the plan exports: bound and copy the plan, run it under `control`,
    write the stream; a cancel of `control` is `KOMIRA_ERR_CANCELLED`, any other refusal -3."""
    if input_length_status(plan_len) != KOMIRA_OK:
        return session[].refuse_too_large(call + String(": plan_len"))
    try:
        var result = plan_result(session[], _copy_in(plan, plan_len), control)
        # Writes `*out_stream` whole, and only once its own checks have passed.
        build_record_batch_stream(result.take_batches(), result.take_schema(), out_stream)
        return KOMIRA_OK
    except e:
        var message = String(e)
        var status = KOMIRA_ERR_CANCELLED if is_cancelled_error(message) else KOMIRA_ERR_ENGINE
        # `plan_result` records its refusals with step and code; one not held is the export check's.
        if not session[].has_error():
            session[].set_error(message^)
        return status


@export
def komira_plan_stream(ctx: Handle, plan: ConstBytes, plan_len: UInt64, out_stream: ArrowStream) abi("C") -> Int32:
    """Decode the `WirePlanEnvelope` `plan[0..plan_len]`, run it with no SQL front end (nothing
    cancels it: `komira_plan_stream_run` takes a run handle) and fill `*out_stream` as
    `komira_sql_stream` does: -1 NULL `ctx`, -2 NULL `plan` or `out_stream`, -5 `plan_len` above
    the bound (not read), -3 a refusal `<step>: <reason>` (`decode`, `bind`, `optimize`, `lower`,
    `execute`)."""
    var refused = _nulls(ctx, Int(plan), Int(out_stream), "komira_plan_stream: plan or out is NULL")
    if refused != KOMIRA_OK:
        return refused
    return _plan_stream(_session(ctx), "komira_plan_stream", plan, plan_len, RunControl(), out_stream)


@export
def komira_plan_stream_run(
    ctx: Handle, plan: ConstBytes, plan_len: UInt64, run: Handle, out_stream: ArrowStream
) abi("C") -> Int32:
    """`komira_plan_stream` under the run handle `run`, as `komira_sql_stream_run` is
    `komira_sql_stream` under it: cancelled from another thread (-6, `*out_stream` untouched,
    last error `QUERY_CANCELLED: execute: <reason>`) and counted into its progress; -2 for a
    NULL `run` too. A plan refused before it runs keeps its refusal; `run` stays the caller's."""
    var refusal = String("komira_plan_stream_run: plan, run or out is NULL")
    var refused = _nulls(ctx, Int(plan), Int(out_stream), refusal, Int(run))
    if refused != KOMIRA_OK:
        return refused
    # SAFETY: `run` is a live run handle (tested non-NULL); the run works on a
    # second handle of its own (`share`), as in `komira_sql_stream_run`.
    var control = _run(run)[].share()
    return _plan_stream(_session(ctx), "komira_plan_stream_run", plan, plan_len, control, out_stream)


@export
def komira_udf_runtime_set(
    ctx: Handle, library: CStr, code_root: CStr, batch_deadline_ms: Int64, options: ConstBytes, options_len: UInt64
) abi("C") -> Int32:
    """Open the UDF runtime `library` with the `key=value` lines of `options[0..options_len]` and
    make it the session's (`so.udf_runtime`): code objects from `code_root`, a batch's call bounded
    by `batch_deadline_ms` (0: the default). -1 NULL `ctx`, -2 a NULL argument, -5 `options_len`
    above the bound, else -3 at step `bind`, the session keeping the runtime it held."""
    var none = String("komira_udf_runtime_set: library, code_root or options is NULL")
    var refused = _nulls(ctx, Int(library), Int(code_root), none)
    if refused != KOMIRA_OK:
        return refused
    var session = _session(ctx)
    if Int(options) == 0 and options_len != 0:
        session[].set_error(none)
        return KOMIRA_ERR_NULL_ARG
    if input_length_status(options_len) != KOMIRA_OK:
        session[].set_error(String("komira_udf_runtime_set: options_len is above ") + String(KOMIRA_MAX_INPUT_BYTES) + " bytes")
        return KOMIRA_ERR_TOO_LARGE
    try:
        var text = String(from_utf8=Span(_copy_in(options, options_len)))
        set_udf_runtime(session[], _c_string(library), _c_string(code_root), Int(batch_deadline_ms), text)
        return KOMIRA_OK
    except e:
        session[].set_refusal(String("bind"), String(e))
        return KOMIRA_ERR_ENGINE


@export
def komira_register_arrow_stream(ctx: Handle, name: CStr, stream: ArrowStream) abi("C") -> Int32:
    """Drain `stream` into a table held in memory and register it as `name`,
    replacing the session's table of that name (`so.register_arrow`). -1 NULL
    `ctx`, -2 NULL `name` or `stream`, else -3 with a last error; nothing is
    registered or replaced on a refusal (src/so/README.md lists each)."""
    if Int(ctx) == 0 or Int(name) == 0 or Int(stream) == 0:
        consumer_release_c_stream(stream)
        if Int(ctx) == 0:
            return KOMIRA_ERR_NULL_CTX
        _session(ctx)[].set_error(String("komira_register_arrow_stream: name or stream is NULL"))
        return KOMIRA_ERR_NULL_ARG
    var session = _session(ctx)
    session[].clear_error()
    try:
        var table_name = _c_string(name)
        check_table_name(table_name)
        # SAFETY: `stream` is non-NULL (tested above) and the caller's live
        # stream for the call; the drain reads it by reference and keeps none.
        register_arrow(session[], table_name, drain_record_batch_stream_table(stream[]))
        return KOMIRA_OK
    except e:
        # Live only if refused before the drain, which releases it on every path.
        consumer_release_c_stream(stream)
        return session[].refuse_at_bind(e)


def _bind_source(export: String, ctx: Handle, name: CStr, src: ConstBytes, n: UInt64, scope: Int32) -> Int32:
    var refused = _nulls(ctx, Int(name), Int(src), export + ": name or source is NULL")
    if refused != KOMIRA_OK:
        return refused
    var session = _session(ctx)
    if input_length_status(n) != KOMIRA_OK:
        return session[].refuse_too_large(export + ": source_len")
    try:
        add_sql_binding(session[], _c_string(name), _copy_in(src, n), scope)
        return KOMIRA_OK
    except e:
        return session[].refuse_at_bind(e)


@export
def komira_bind_source(
    ctx: Handle, name: CStr, source: ConstBytes, source_len: UInt64, scope: Int32
) abi("C") -> Int32:
    """Bind or replace the table `name` as the `WireBoundSource` bytes `source[0..source_len]`, which a
    plan's scan reads by that name (`WireParquetSource.bound_source`); refusals: src/so/README.md."""
    return _bind_source("komira_bind_source", ctx, name, source, source_len, scope)


@export
def komira_add_sql_binding(
    ctx: Handle, name: CStr, source: ConstBytes, source_len: UInt64, scope: Int32
) abi("C") -> Int32:
    """`komira_bind_source` under its first name (ABI 1.10), naming itself in its NULL and length errors."""
    return _bind_source("komira_add_sql_binding", ctx, name, source, source_len, scope)


@export
def komira_bound_source(
    ctx: Handle, name: CStr,
    # SAFETY: the caller's buffer of `out_cap` writable bytes, alive for the call, not kept; `_emit` writes at most `out_cap`.
    out_buf: UnsafePointer[UInt8, MutUntrackedOrigin],
    out_cap: UInt64,
    # SAFETY: the caller's one `uint64_t` slot, alive for the call, not kept, written after `_nulls` refuses NULL.
    out_len: UnsafePointer[UInt64, MutUntrackedOrigin],
) abi("C") -> Int32:
    """The `WireParquetSource` of the table `name` bound by `komira_bind_source` (two-call); -3 (bind) if unbound or not Parquet."""
    var refused = _nulls(ctx, Int(name), Int(out_len), "komira_bound_source: name or out_len is NULL")
    if refused != KOMIRA_OK:
        return refused
    var session = _session(ctx)
    try:
        var bytes = bound_source_bytes(session[], _c_string(name))
        return _emit(session, Span(bytes), out_buf, out_cap, out_len)
    except e:
        return session[].refuse_at_bind(e)
