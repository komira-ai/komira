# =============================================================================
# FFI-BOUNDARY: komira_so_session/session_ffi.mojo -- the C calls of libkomira
# on a session's tables, SQL and credentials, behind functions that take and
# return Mojo values.
# =============================================================================
#
# komira_plan_harness/door_ffi.mojo makes the calls of a plan door; this file
# makes the rest of libkomira's calls on the same context, which a
# `DoorSession` owns. Each function borrows the session's library slot and
# context (`DoorSession._lib`, `DoorSession._ctx`) for one synchronous call
# and keeps neither. It says what a call returned; how a refusal is read and
# worded is so_session.mojo's.
#
# The calls (src/so/abi/komira.tsv has their types):
#
#   int32_t komira_register_parquet(void *ctx, const char *name, const char *path)
#   int32_t komira_register_json(...)               as komira_register_parquet
#   int32_t komira_register_csv(void *ctx, const char *name, const char *path,
#                               uint8_t sep, int32_t has_header,
#                               int32_t all_varchar)
#   int32_t komira_register_arrow_stream(void *ctx, const char *name,
#                                        struct ArrowArrayStream *stream)
#   int32_t komira_sql_stream(void *ctx, const char *sql,
#                             struct ArrowArrayStream *out)
#   int32_t komira_sql_stream_run(void *ctx, const char *sql, void *run,
#                                 struct ArrowArrayStream *out)
#   int32_t komira_csv_binding(void *ctx, const char *path, uint8_t sep,
#                              int32_t has_header, int32_t all_varchar,
#                              uint8_t *out, uint64_t cap, uint64_t *out_len)
#   int32_t komira_csv_binding_with_skip(void *ctx, const char *path,
#                              uint8_t sep, int32_t has_header,
#                              int32_t all_varchar, int64_t skip,
#                              uint8_t *out, uint64_t cap, uint64_t *out_len)
#   int32_t komira_plan_render(void *ctx, const uint8_t *plan, uint64_t len,
#                              uint8_t *out, uint64_t cap, uint64_t *out_len)
#   int32_t komira_credential_add(void *ctx, int32_t kind, const char *name,
#                                 int32_t *out_id)
#   int32_t komira_credential_set(void *ctx, int32_t id, int32_t field,
#                                 const uint8_t *value, uint64_t len)
#   int32_t komira_credential_seal(void *ctx, int32_t id, int32_t scope)
#   int32_t komira_add_sql_binding(void *ctx, const char *name,
#                                  const uint8_t *source, uint64_t len,
#                                  int32_t scope)
#   int32_t komira_bind_source(...)                 as komira_add_sql_binding
#   int32_t komira_udf_runtime_set(void *ctx, const char *library,
#                                  const char *code_root, int64_t deadline_ms,
#                                  const uint8_t *options, uint64_t len)
#
# Who owns and frees each pointer:
#   - the library slot and ctx: the DoorSession's (door_ffi.mojo), borrowed
#     for the call.
#   - a run handle: the DoorRun's, borrowed for the call.
#   - a name, a path or SQL text: a NUL-terminated copy in a List of the call,
#     borrowed by the library until the call returns.
#   - value, source, plan and option bytes: the caller's List, borrowed for the
#     call; the library copies them and keeps no pointer. An empty List is
#     passed with length 0.
#   - an `*out_id` or `*out_len` slot and an output buffer: Lists of the call,
#     read after it.
#   - the ArrowArrayStream box of a SQL call: allocated and freed here, around
#     one call; the stream's own buffers belong to the library until its
#     release callback runs, which drain_record_batch_stream_table calls.
#   - the ArrowArrayStream box of komira_register_arrow_stream: allocated and
#     filled here (build_record_batch_stream moves the table into it), handed
#     to the library, which drains and releases it; released here when the
#     library left it live, then freed here.
# =============================================================================

from std.memory.alloc import unsafe_alloc

from arrow.table import Table
from arrow_ipc.c_data_stream import (
    CArrowArrayStream,
    build_record_batch_stream,
    consumer_release_c_stream,
)
from arrow_ipc.c_stream_table import drain_record_batch_stream_table
from komira_plan_harness.door_ffi import (
    DOOR_ERR_BUFFER_TOO_SMALL,
    DOOR_OK,
    FILL_STEP,
    DoorRun,
    DoorSession,
    PathAnswer,
    PlanAnswer,
    bad_return,
)

comptime _Void = Pointer[NoneType, MutUntrackedOrigin]
comptime _Bytes = Pointer[UInt8, MutUntrackedOrigin]

comptime UNWRITTEN_ID: Int32 = -0x5A5A5A5A
"""What an `*out_id` slot holds before komira_credential_add, so a slot the
library left alone is told from one it wrote."""


def c_text(text: String) -> List[UInt8]:
    """`text` as the bytes of a C string: its bytes, then a NUL."""
    var out = List[UInt8](capacity=text.byte_length() + 1)
    out.extend(text.as_bytes())
    out.append(0)
    return out^


def _null_bytes() -> _Bytes:
    # SAFETY: Optional of a pointer has the layout of the bare pointer, and
    # None is the all-zero (NULL) pattern; the result is only passed as a C
    # NULL argument, never dereferenced.
    var none: Optional[_Bytes] = None
    return Pointer(to=none).unsafe_bitcast[_Bytes]()[]


def _bytes_arg(bytes: List[UInt8]) -> _Bytes:
    """The buffer of `bytes` for a `(const uint8_t *, uint64_t)` pair: NULL for
    an empty List, whose length 0 the library reads nothing for."""
    if len(bytes) == 0:
        return _null_bytes()
    # SAFETY: the caller's List outlives the one call this is passed to, and
    # the library only reads `len(bytes)` bytes of it.
    return bytes.unsafe_ptr().unsafe_origin_cast[MutUntrackedOrigin]()


def two_texts[symbol: StaticString](session: DoorSession, first: String, second: String) -> Int32:
    """`int32_t <symbol>(ctx, const char *first, const char *second)`:
    komira_register_parquet and komira_register_json."""
    var a = c_text(first)
    var b = c_text(second)
    # SAFETY: the library slot and ctx are the live DoorSession's; both texts
    # end in a NUL and are this call's Lists, which the library keeps no
    # pointer to.
    return session._lib[].call[symbol, Int32](session._ctx, a.unsafe_ptr(), b.unsafe_ptr())


def register_csv(
    session: DoorSession, name: String, path: String, separator: UInt8, has_header: Int32, all_varchar: Int32
) -> Int32:
    """komira_register_csv."""
    var n = c_text(name)
    var p = c_text(path)
    # SAFETY: as `two_texts`; the other arguments are values.
    return session._lib[].call["komira_register_csv", Int32](
        session._ctx, n.unsafe_ptr(), p.unsafe_ptr(), separator, has_header, all_varchar
    )


def register_arrow_stream(session: DoorSession, name: String, var table: Table) raises -> Int32:
    """komira_register_arrow_stream of a stream that gives `table`'s chunks
    under its schema. The stream is released once, by the library or, when
    the library left it live, here. Raises the exporter's error for a column
    type the Arrow C stream does not carry, before any call."""
    var n = c_text(name)
    var schema = table.schema().copy()
    var chunks = table.take_chunks()
    # SAFETY: one heap slot for the stream, untracked because arrow_ipc's
    # C-stream functions take that origin; freed on every path below.
    var box = unsafe_alloc[CArrowArrayStream](1).unsafe_origin_cast[MutUntrackedOrigin]()
    box.unsafe_write(CArrowArrayStream())
    try:
        build_record_batch_stream(chunks^, schema^, box)
    except e:
        box.unsafe_free()
        raise e^
    # SAFETY: the library slot and ctx are the live DoorSession's; the name
    # ends in a NUL; the box holds a live stream the library may drain and
    # release before it returns.
    var rc = session._lib[].call["komira_register_arrow_stream", Int32](session._ctx, n.unsafe_ptr(), box)
    # SAFETY: the box is still allocated; a library that left the stream live
    # leaves it to its producer, which releases it once here.
    if not box[].is_released():
        consumer_release_c_stream(box)
    box.unsafe_free()
    return rc


def sql_stream(session: DoorSession, sql: String) raises -> PlanAnswer:
    """komira_sql_stream: the status, and on DOOR_OK the stream drained into a
    Table (every buffer copied, the stream released once). Raises
    SO_SESSION_OUT_TOUCHED_ON_REFUSAL when a refusal wrote the out stream, and
    the drain's error."""
    return _sql_stream(session, sql, None)


def sql_stream_run(session: DoorSession, sql: String, run: DoorRun) raises -> PlanAnswer:
    """`sql_stream` through komira_sql_stream_run, under `run`, a handle of the
    session's library (SoSession checks that)."""
    return _sql_stream(session, sql, run._run)


# SAFETY: `run`, when given, is the live handle of a DoorRun its caller borrows
# for this call; it is passed on once and not kept.
def _sql_stream(session: DoorSession, sql: String, run: Optional[_Void]) raises -> PlanAnswer:
    """The body of both: `run` picks the call."""
    var text = c_text(sql)
    # SAFETY: one heap slot for the ArrowArrayStream, untracked because the
    # library writes it through a C pointer; freed on every path below.
    var box = unsafe_alloc[CArrowArrayStream](1).unsafe_origin_cast[MutUntrackedOrigin]()
    box.unsafe_write(CArrowArrayStream())
    var rc: Int32
    # SAFETY: the library slot and ctx are the live DoorSession's; the text
    # ends in a NUL; `run`, when given, is a live handle (above); the box is
    # written by the library only on DOOR_OK.
    if run:
        rc = session._lib[].call["komira_sql_stream_run", Int32](
            session._ctx, text.unsafe_ptr(), run.value(), box
        )
    else:
        rc = session._lib[].call["komira_sql_stream", Int32](session._ctx, text.unsafe_ptr(), box)
    if rc != DOOR_OK:
        # SAFETY: the box is still allocated; a refusal leaves it as written.
        var touched = not box[].is_released()
        box.unsafe_free()
        if touched:
            raise Error("SO_SESSION_OUT_TOUCHED_ON_REFUSAL: a refused SQL call wrote its out stream")
        return PlanAnswer(rc, None)
    try:
        # SAFETY: on DOOR_OK the box holds a live stream this call owns; the
        # drain copies every buffer and calls its release once, on every path.
        var table = drain_record_batch_stream_table(box[])
        box.unsafe_free()
        return PlanAnswer(rc, table^)
    except e:
        box.unsafe_free()
        raise e^


def _two_call_answer(symbol: String, rc: Int32, need: UInt64, n: Int, var bytes: List[UInt8]) raises -> PathAnswer:
    """The fill's answer of a two-call protocol whose probe reported `n`."""
    if rc != DOOR_OK:
        raise bad_return(symbol, rc, String(FILL_STEP))
    if need != UInt64(n):
        raise Error(
            String("PLAN_DOOR_LENGTH_MISMATCH: the probe of ") + symbol + " reported " + String(n)
            + " bytes, the fill reported " + String(need)
        )
    return PathAnswer(DOOR_OK, bytes^)


def csv_binding(
    session: DoorSession, path: String, separator: UInt8, has_header: Int32, all_varchar: Int32
) raises -> PathAnswer:
    """komira_csv_binding by the two-call protocol (door_ffi.mojo's
    `path_bytes`): a status of the probe other than "too small" is an answer
    with no bytes."""
    var p = c_text(path)
    var need: List[UInt64] = [0]
    # SAFETY: the library slot and ctx are the live DoorSession's; the path
    # ends in a NUL; the probe's `out` is NULL with `cap` 0, so the library
    # may write only `need[0]`.
    var rc = session._lib[].call["komira_csv_binding", Int32](
        session._ctx, p.unsafe_ptr(), separator, has_header, all_varchar, _null_bytes(), UInt64(0), need.unsafe_ptr()
    )
    if rc != DOOR_ERR_BUFFER_TOO_SMALL:
        return PathAnswer(rc, List[UInt8]())
    var n = Int(need[0])
    var bytes = List[UInt8](length=n, fill=0)
    # SAFETY: `bytes` holds `n` bytes and `cap` says `n`; the Lists are this
    # call's and are read after it.
    rc = session._lib[].call["komira_csv_binding", Int32](
        session._ctx, p.unsafe_ptr(), separator, has_header, all_varchar, bytes.unsafe_ptr(), UInt64(n), need.unsafe_ptr()
    )
    return _two_call_answer(String("komira_csv_binding"), rc, need[0], n, bytes^)


def csv_binding_with_skip(
    session: DoorSession, path: String, separator: UInt8, has_header: Int32, all_varchar: Int32, skip: Int64
) raises -> PathAnswer:
    """komira_csv_binding_with_skip by the two-call protocol, as
    `csv_binding`: the first `skip` lines are skipped before the header."""
    var p = c_text(path)
    var need: List[UInt64] = [0]
    # SAFETY: as `csv_binding`; `skip` is a value.
    var rc = session._lib[].call["komira_csv_binding_with_skip", Int32](
        session._ctx, p.unsafe_ptr(), separator, has_header, all_varchar, skip, _null_bytes(), UInt64(0), need.unsafe_ptr()
    )
    if rc != DOOR_ERR_BUFFER_TOO_SMALL:
        return PathAnswer(rc, List[UInt8]())
    var n = Int(need[0])
    var bytes = List[UInt8](length=n, fill=0)
    # SAFETY: `bytes` holds `n` bytes and `cap` says `n`; the Lists are this
    # call's and are read after it.
    rc = session._lib[].call["komira_csv_binding_with_skip", Int32](
        session._ctx, p.unsafe_ptr(), separator, has_header, all_varchar, skip, bytes.unsafe_ptr(), UInt64(n), need.unsafe_ptr()
    )
    return _two_call_answer(String("komira_csv_binding_with_skip"), rc, need[0], n, bytes^)


def plan_render(session: DoorSession, plan: List[UInt8]) raises -> PathAnswer:
    """komira_plan_render by the two-call protocol, as `csv_binding`."""
    var need: List[UInt64] = [0]
    # SAFETY: the library slot and ctx are the live DoorSession's; the plan is
    # the caller's List, read for `len(plan)` bytes; the probe's `out` is NULL
    # with `cap` 0, so the library may write only `need[0]`.
    var rc = session._lib[].call["komira_plan_render", Int32](
        session._ctx, _bytes_arg(plan), UInt64(len(plan)), _null_bytes(), UInt64(0), need.unsafe_ptr()
    )
    if rc != DOOR_ERR_BUFFER_TOO_SMALL:
        return PathAnswer(rc, List[UInt8]())
    var n = Int(need[0])
    var bytes = List[UInt8](length=n, fill=0)
    # SAFETY: `bytes` holds `n` bytes and `cap` says `n`; the Lists are this
    # call's and are read after it.
    rc = session._lib[].call["komira_plan_render", Int32](
        session._ctx, _bytes_arg(plan), UInt64(len(plan)), bytes.unsafe_ptr(), UInt64(n), need.unsafe_ptr()
    )
    return _two_call_answer(String("komira_plan_render"), rc, need[0], n, bytes^)


def credential_add(session: DoorSession, kind: Int32, name: String) -> Tuple[Int32, Int32]:
    """komira_credential_add: its status and what its `*out_id` slot then held
    (UNWRITTEN_ID when the library left it alone)."""
    var n = c_text(name)
    var id: List[Int32] = [UNWRITTEN_ID]
    # SAFETY: the library slot and ctx are the live DoorSession's; the name
    # ends in a NUL; `id` is this call's List, read after it.
    var rc = session._lib[].call["komira_credential_add", Int32](session._ctx, kind, n.unsafe_ptr(), id.unsafe_ptr())
    return (rc, id[0])


def credential_set(session: DoorSession, id: Int32, field: Int32, value: List[UInt8]) -> Int32:
    """komira_credential_set of `value`'s bytes."""
    # SAFETY: the library slot and ctx are the live DoorSession's; the value is
    # the caller's List, read for `len(value)` bytes.
    return session._lib[].call["komira_credential_set", Int32](
        session._ctx, id, field, _bytes_arg(value), UInt64(len(value))
    )


def credential_seal(session: DoorSession, id: Int32, scope: Int32) -> Int32:
    """komira_credential_seal."""
    # SAFETY: the library slot and ctx are the live DoorSession's; the rest are
    # values.
    return session._lib[].call["komira_credential_seal", Int32](session._ctx, id, scope)


def source_call[symbol: StaticString](session: DoorSession, name: String, source: List[UInt8], scope: Int32) -> Int32:
    """`int32_t <symbol>(ctx, name, source, len, scope)`:
    komira_add_sql_binding and komira_bind_source."""
    var n = c_text(name)
    # SAFETY: the library slot and ctx are the live DoorSession's; the name
    # ends in a NUL; the source is the caller's List, read for `len(source)`
    # bytes.
    return session._lib[].call[symbol, Int32](
        session._ctx, n.unsafe_ptr(), _bytes_arg(source), UInt64(len(source)), scope
    )


def udf_runtime_set(
    session: DoorSession, library: String, code_root: String, deadline_ms: Int64, options: List[UInt8]
) -> Int32:
    """komira_udf_runtime_set."""
    var lib = c_text(library)
    var root = c_text(code_root)
    # SAFETY: the library slot and ctx are the live DoorSession's; both texts
    # end in a NUL; the options are the caller's List, read for `len(options)`
    # bytes.
    return session._lib[].call["komira_udf_runtime_set", Int32](
        session._ctx, lib.unsafe_ptr(), root.unsafe_ptr(), deadline_ms, _bytes_arg(options), UInt64(len(options))
    )
