# FFI-BOUNDARY: a stand-in libkomira for komira's test_library, which opens it
# with komira._lib.open_library and calls it as komira calls libkomira. The
# caller owns every buffer passed in; this library writes into the ones it is
# given (at most their stated capacity) and keeps no pointer. It allocates
# nothing, so nothing is freed. Its exports take the caller's buffers as
# `UnsafePointer[..., MutUntrackedOrigin]` because the C interface they
# stand in for does; tests/pointer_lint_ffi.tsv names this file.
"""A stand-in libkomira whose answers are chosen by the context word.

komira_ctx_new answers NULL; komira_ctx_new_with_options answers NULL for 999
workers and otherwise the worker count itself, so a test picks the mode of a
context by the workers it asks for. The decimal digits of that word choose:

- ones: the step komira_last_error_step reports (0 to 9);
- tens: komira_last_error: 0 the text `stand-in refusal`; 1 status -2 on the
  first call; 2 a length that changes between the two calls; 3 an empty text;
  4 status -2 on the second call;
- hundreds: komira_last_error_code: 0 none; 1 `PLAN_WIRE_MALFORMED`; 2 status
  -2;
- thousands: komira_plan_stream and komira_plan_stream_run: 0 status -3; 1
  status 0 with the stream left as the caller wrote it (released);
- ten thousands: komira_parquet_source, komira_csv_binding and
  komira_json_binding: 0 status -3; then, over the bytes `abc`, the tens
  digit's meanings for komira_last_error from 1 on (1 the bytes; 2 a length
  that changes; 3 none; 4 status -2 on the second call);
- hundred thousands: komira_credential_add, komira_credential_set,
  komira_credential_seal and komira_bind_source: 0 status 0; otherwise status
  -3. komira_credential_add writes the id 7. komira_bound_source answers as
  komira_parquet_source does, by the ten thousands digit.

komira_ctx_free does nothing. A run handle is the word 1, never freed or
cancelled for real, and its progress reads 0 of 0. The stand-in has no SQL
call: komira makes none.
"""

comptime _TEXT = "stand-in refusal"
comptime _CODE = "PLAN_WIRE_MALFORMED"
comptime _SOURCE = "abc"


def _digit(ctx: Int, place: Int) -> Int:
    return (ctx // place) % 10


def _answer(
    text: StaticString,
    mode: Int,
    buf: UnsafePointer[UInt8, MutUntrackedOrigin],
    cap: UInt64,
    out_len: UnsafePointer[UInt64, MutUntrackedOrigin],
) -> Int32:
    """The two-call protocol over `text`, bent by `mode` (the tens digit's
    meanings for komira_last_error)."""
    if mode == 1:
        return -2
    var bytes = text.as_bytes()
    var n = 0 if mode == 3 else len(bytes)
    if mode == 4 and cap != 0:
        return -2
    # SAFETY: `out_len` is the caller's UInt64, writable for this call.
    out_len[] = UInt64(n + 1) if mode == 2 and cap != 0 else UInt64(n)
    if n == 0:
        return 0
    if cap < UInt64(n):
        return -4
    for i in range(n):
        # SAFETY: the caller's buffer holds `cap` >= n bytes.
        buf[i] = bytes[i]
    return 0


@export
def komira_abi_version() abi("C") -> Int32:
    return 2000


@export
def komira_ctx_new() abi("C") -> Int:
    return 0


@export
def komira_ctx_new_with_options(workers: Int64, budget: Int64) abi("C") -> Int:
    if workers == 999:
        return 0
    return Int(workers)


@export
def komira_ctx_free(ctx: Int) abi("C"):
    pass


@export
def komira_last_error(
    ctx: Int,
    buf: UnsafePointer[UInt8, MutUntrackedOrigin],
    cap: UInt64,
    out_len: UnsafePointer[UInt64, MutUntrackedOrigin],
) abi("C") -> Int32:
    return _answer(_TEXT, _digit(ctx, 10), buf, cap, out_len)


@export
def komira_last_error_code(
    ctx: Int,
    buf: UnsafePointer[UInt8, MutUntrackedOrigin],
    cap: UInt64,
    out_len: UnsafePointer[UInt64, MutUntrackedOrigin],
) abi("C") -> Int32:
    var mode = _digit(ctx, 100)
    if mode == 2:
        return -2
    return _answer(_CODE, 0 if mode == 1 else 3, buf, cap, out_len)


@export
def komira_last_error_step(ctx: Int) abi("C") -> Int32:
    return Int32(_digit(ctx, 1))


@export
def komira_plan_stream(ctx: Int, plan: Int, plan_len: UInt64, out_stream: Int) abi("C") -> Int32:
    if _digit(ctx, 1000) == 1:
        return 0
    return -3


@export
def komira_plan_stream_run(ctx: Int, plan: Int, plan_len: UInt64, run: Int, out_stream: Int) abi("C") -> Int32:
    if _digit(ctx, 1000) == 1:
        return 0
    return -3


@export
def komira_run_new() abi("C") -> Int:
    return 1


@export
def komira_run_free(run: Int) abi("C"):
    pass


@export
def komira_run_cancel(run: Int) abi("C") -> Int32:
    return 0


@export
def komira_run_progress(
    run: Int,
    # SAFETY: the caller's one UInt64 slot (a List[UInt64] of length 1), alive
    # for this call; written once, and no pointer is kept after it returns.
    done: UnsafePointer[UInt64, MutUntrackedOrigin],
    # SAFETY: as `done`.
    total: UnsafePointer[UInt64, MutUntrackedOrigin],
) abi("C") -> Int32:
    done[] = 0
    total[] = 0
    return 0


@export
def komira_parquet_source(
    ctx: Int,
    path: Int,
    hive: Int32,
    buf: UnsafePointer[UInt8, MutUntrackedOrigin],
    cap: UInt64,
    out_len: UnsafePointer[UInt64, MutUntrackedOrigin],
) abi("C") -> Int32:
    var mode = _digit(ctx, 10000)
    if mode == 0:
        return -3
    return _answer(_SOURCE, 0 if mode == 1 else mode, buf, cap, out_len)


@export
def komira_csv_binding(
    ctx: Int,
    path: Int,
    separator: UInt8,
    has_header: Int32,
    all_varchar: Int32,
    # SAFETY: the caller's buffer (komira._lib._source_call's List[UInt8]),
    # alive for this call and writable for `cap` bytes; forwarded to
    # komira_parquet_source, which writes at most `cap` bytes into it and keeps
    # no pointer after it returns.
    buf: UnsafePointer[UInt8, MutUntrackedOrigin],
    cap: UInt64,
    # SAFETY: the caller's one UInt64 length slot (a List[UInt64] of length 1),
    # alive for this call; forwarded to komira_parquet_source, which writes it
    # once and keeps no pointer after it returns.
    out_len: UnsafePointer[UInt64, MutUntrackedOrigin],
) abi("C") -> Int32:
    return komira_parquet_source(ctx, path, 0, buf, cap, out_len)


@export
def komira_json_binding(
    ctx: Int,
    path: Int,
    # SAFETY: the caller's buffer (komira._lib._source_call's List[UInt8]),
    # alive for this call and writable for `cap` bytes; forwarded to
    # komira_parquet_source, which writes at most `cap` bytes into it and keeps
    # no pointer after it returns.
    buf: UnsafePointer[UInt8, MutUntrackedOrigin],
    cap: UInt64,
    # SAFETY: the caller's one UInt64 length slot (a List[UInt64] of length 1),
    # alive for this call; forwarded to komira_parquet_source, which writes it
    # once and keeps no pointer after it returns.
    out_len: UnsafePointer[UInt64, MutUntrackedOrigin],
) abi("C") -> Int32:
    return komira_parquet_source(ctx, path, 0, buf, cap, out_len)


@export
def komira_credential_add(
    ctx: Int,
    kind: Int32,
    name: Int,
    # SAFETY: the caller's one Int32 id slot (a List[Int32] of length 1), alive
    # for this call; written once, and no pointer is kept after it returns.
    out_id: UnsafePointer[Int32, MutUntrackedOrigin],
) abi("C") -> Int32:
    if _digit(ctx, 100000) != 0:
        return -3
    out_id[] = 7
    return 0


@export
def komira_credential_set(ctx: Int, cred_id: Int32, field: Int32, value: Int, value_len: UInt64) abi("C") -> Int32:
    return 0 if _digit(ctx, 100000) == 0 else -3


@export
def komira_credential_seal(ctx: Int, cred_id: Int32, scope: Int32) abi("C") -> Int32:
    return 0 if _digit(ctx, 100000) == 0 else -3


@export
def komira_bind_source(ctx: Int, name: Int, source: Int, source_len: UInt64, scope: Int32) abi("C") -> Int32:
    return 0 if _digit(ctx, 100000) == 0 else -3


@export
def komira_bound_source(
    ctx: Int,
    name: Int,
    # SAFETY: the caller's buffer (komira._lib.bound_source's List[UInt8]),
    # alive for this call and writable for `cap` bytes; forwarded to
    # komira_parquet_source, which writes at most `cap` bytes into it and keeps
    # no pointer after it returns.
    buf: UnsafePointer[UInt8, MutUntrackedOrigin],
    cap: UInt64,
    # SAFETY: the caller's one UInt64 length slot (a List[UInt64] of length 1),
    # alive for this call; forwarded to komira_parquet_source, which writes it
    # once and keeps no pointer after it returns.
    out_len: UnsafePointer[UInt64, MutUntrackedOrigin],
) abi("C") -> Int32:
    return komira_parquet_source(ctx, name, 0, buf, cap, out_len)
