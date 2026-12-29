# =============================================================================
# FFI-BOUNDARY: komira_plan_harness/door_ffi.mojo -- the C calls of a library
# that runs plans, behind functions that take and return Mojo values.
# =============================================================================
#
# Two clients share it: door.mojo's PlanDoor (a plan door, a library named on
# the command line) and komira_so_door's SoDoor (libkomira, found by name). It
# is the only code of either that holds a foreign pointer. It says what a call
# returned; which library is accepted, and how a refusal is worded, is the
# client's.
#
# The calls, by the client that makes each:
#
#   int32_t komira_abi_version(void)                                  both
#   void    komira_ctx_free(void *ctx)                                both
#   int32_t komira_plan_stream(void *ctx, const uint8_t *plan, uint64_t len,
#                              struct ArrowArrayStream *out)          both
#   void   *komira_ctx_new(void)                                      PlanDoor
#   const char *komira_last_error(void *ctx)                          PlanDoor
#   int32_t komira_plan_bytes(void *ctx, const uint8_t *plan, uint64_t len,
#                             uint8_t *out, uint64_t cap, uint64_t *out_len)
#                                                                     PlanDoor
#   void   *komira_ctx_new_with_options(int64_t workers, int64_t budget)
#                                                                     SoDoor
#   int32_t komira_last_error(void *ctx, uint8_t *out, uint64_t cap,
#                             uint64_t *out_len)                      SoDoor
#   int32_t komira_last_error_code(...)     as komira_last_error      SoDoor
#   int32_t komira_last_error_step(void *ctx)                         SoDoor
#   int32_t komira_arrow_binding(void *ctx, const char *path, uint8_t *out,
#                                uint64_t cap, uint64_t *out_len)     SoDoor
#   int32_t komira_orc_binding(...)         as komira_arrow_binding   SoDoor
#   int32_t komira_parquet_schema(...)      as komira_arrow_binding   SoDoor
#   int32_t komira_parquet_source(void *ctx, const char *path,
#                                 int32_t hive_partitioning, uint8_t *out,
#                                 uint64_t cap, uint64_t *out_len)    SoDoor
#   int32_t komira_plan_stream_run(void *ctx, const uint8_t *plan, uint64_t len,
#                                  void *run, struct ArrowArrayStream *out)
#                                                                     SoDoor
#   void   *komira_run_new(void)                                      SoDoor
#   void    komira_run_free(void *run)                                SoDoor
#   int32_t komira_run_cancel(void *run)                              SoDoor
#   int32_t komira_run_progress(void *run, uint64_t *done, uint64_t *total)
#                                                                     SoDoor
#
# komira_last_error has two C signatures under one name: a plan door's and
# libkomira's. A client calls the method of the library it opened:
# `last_error_text` or `copied_text`.
#
# Who owns and frees each pointer:
#   - the OwnedDLHandle: allocated by DoorLibrary, never freed, so the library
#     is never dlclosed. A Mojo library closed while its runtime's globals or
#     threads are live kills the process at exit (the same reason the dlopen
#     gate drivers of arrow_ipc never close theirs). One leaked handle and
#     one loader reference per DoorLibrary.
#   - ctx: created by komira_ctx_new or komira_ctx_new_with_options, owned by
#     the DoorSession, freed exactly once by komira_ctx_free in its destructor.
#   - run: created by komira_run_new, owned by the DoorRun, freed exactly once
#     by komira_run_free in its destructor; a plan call borrows it.
#   - a `const char *` last error: owned by the library's session, valid until
#     the next call on it; copied into a String at once.
#   - the plan bytes: the caller's List, borrowed for one synchronous call.
#   - a path: a NUL-terminated copy in a List of the call, borrowed by the
#     library until the call returns.
#   - the ArrowArrayStream box: allocated and freed here, around one call; the
#     stream's own buffers belong to the library until its release callback
#     runs, and drain_record_batch_stream calls it.
#   - an `*out_len` slot and an output buffer: Lists of the call, passed by
#     their own (tracked) pointers; the buffer is returned.
# =============================================================================

from std.ffi import OwnedDLHandle
from std.memory.alloc import unsafe_alloc
from std.sys import size_of

from arrow.schema import RecordBatch, Schema
from arrow.table import Table
from arrow_ipc.c_data_stream import (
    CArrowArrayStream,
    c_abi_stream_schema,
    consumer_release_c_stream,
    drain_record_batch_stream,
)
from containers.slab import Slab

comptime DOOR_OK: Int32 = 0
comptime DOOR_ERR_NULL_CTX: Int32 = -1
comptime DOOR_ERR_NULL_ARG: Int32 = -2
comptime DOOR_ERR_ENGINE: Int32 = -3
comptime DOOR_ERR_BUFFER_TOO_SMALL: Int32 = -4

comptime UNWRITTEN: UInt64 = 0xA5A5A5A5A5A5A5A5
"""What an out slot holds before a call, so a slot the library left alone is
told from one it wrote."""

comptime _Void = Pointer[NoneType, MutUntrackedOrigin]
comptime _Bytes = Pointer[UInt8, MutUntrackedOrigin]

comptime _STREAM_WORDS = 5
comptime _MAX_ERROR = 1 << 20
comptime _GUARD = 8
comptime _GUARD_BYTE: UInt8 = 0xCD

comptime PROBE_STEP = "to the probe (out NULL, cap 0)"
comptime RUN_STEP = "for a live run handle"
comptime FILL_STEP = "to the fill (cap = the probe's length)"


def code_name(rc: Int32) -> String:
    """The name of a status, `unknown code <rc>` for one this file does not
    know."""
    if rc == DOOR_OK:
        return String("DOOR_OK")
    if rc == DOOR_ERR_NULL_CTX:
        return String("DOOR_ERR_NULL_CTX")
    if rc == DOOR_ERR_NULL_ARG:
        return String("DOOR_ERR_NULL_ARG")
    if rc == DOOR_ERR_ENGINE:
        return String("DOOR_ERR_ENGINE")
    if rc == DOOR_ERR_BUFFER_TOO_SMALL:
        return String("DOOR_ERR_BUFFER_TOO_SMALL")
    return String("unknown code ") + String(Int(rc))


def bad_return(symbol: String, rc: Int32, step: String) -> Error:
    """PLAN_DOOR_BAD_RETURN: `symbol` answered `rc`, which the protocol does
    not allow at `step`."""
    return Error(
        String("PLAN_DOOR_BAD_RETURN: ") + symbol + " returned " + code_name(rc)
        + " " + step
    )


def _require_plan(plan: List[UInt8]) raises:
    if len(plan) == 0:
        raise Error("PLAN_DOOR_EMPTY_PLAN: a plan is at least one byte (an empty List has no buffer to pass)")


def _null_bytes() -> _Bytes:
    # SAFETY: Optional of a pointer has the layout of the bare pointer, and
    # None is the all-zero (NULL) pattern; the result is only passed as a C
    # NULL argument, never dereferenced.
    var none: Optional[_Bytes] = None
    return Pointer(to=none).unsafe_bitcast[_Bytes]()[]


struct DoorLibrary(Movable):
    """An opened shared library, for the life of the process: it is never
    closed (the file header says why)."""

    # SAFETY: a heap slot holding the library's OwnedDLHandle, written once by
    # the constructor before any `_lib[]` read and never freed, so the copy a
    # DoorSession keeps stays valid too. The untracked origin is the slot's: it
    # is no Mojo value's storage.
    var _lib: Pointer[OwnedDLHandle, MutUntrackedOrigin]

    def __init__(out self, path: String) raises:
        """dlopen `path` (a file name is looked up on the loader's search
        path). Raises the loader's error."""
        # SAFETY: one heap slot, re-originated to the untracked origin because
        # it outlives every Mojo scope; freed here only when nothing was
        # written to it.
        var lib = unsafe_alloc[OwnedDLHandle](1).unsafe_origin_cast[MutUntrackedOrigin]()
        try:
            # SAFETY: `lib` is a fresh one-element allocation; written once.
            lib.unsafe_write(OwnedDLHandle(path))
        except e:
            lib.unsafe_free()
            raise e^
        self._lib = lib

    def has_symbol(self, name: String) -> Bool:
        # SAFETY: `_lib[]` is the slot the constructor wrote (never freed).
        return self._lib[].check_symbol(name)

    def first_missing(self, names: List[String]) -> Optional[String]:
        """The first of `names` the library does not export, if any."""
        for i in range(len(names)):
            if not self.has_symbol(names[i]):
                return names[i].copy()
        return None

    def abi_version(self) -> Int32:
        """komira_abi_version(), whose symbol the caller checked is there."""
        # SAFETY: `_lib[]` is the slot the constructor wrote (never freed);
        # the call takes nothing.
        return self._lib[].call["komira_abi_version", Int32]()


struct PlanAnswer(Movable):
    """What komira_plan_stream answered: its status, and the result when that
    is DOOR_OK."""

    var status: Int32
    var table: Optional[Table]

    def __init__(out self, status: Int32, var table: Optional[Table]):
        self.status = status
        self.table = table^


struct PathAnswer(Movable):
    """What a call that describes the file at a path answered: its status, and
    the bytes when that is DOOR_OK."""

    var status: Int32
    var bytes: List[UInt8]

    def __init__(out self, status: Int32, var bytes: List[UInt8]):
        self.status = status
        self.bytes = bytes^


struct BytesAnswer(Movable):
    """What one komira_plan_bytes call answered: its status, what its
    `*out_len` slot then held (UNWRITTEN when the library left it alone), the
    buffer (empty for the probe), and whether the library wrote past it."""

    var status: Int32
    var out_len: UInt64
    var bytes: List[UInt8]
    var overran: Bool

    def __init__(out self, status: Int32, out_len: UInt64, var bytes: List[UInt8], overran: Bool):
        self.status = status
        self.out_len = out_len
        self.bytes = bytes^
        self.overran = overran


struct RunProgress(Copyable, Movable):
    """What komira_run_progress reports: the segments the runs given a handle
    finished, and those they counted."""

    var done: Int
    var total: Int

    def __init__(out self, done: Int, total: Int):
        self.done = done
        self.total = total


struct DoorRun(Movable):
    """One run handle of a library, which cancels the plans run under it and
    counts their segments. Not Copyable: it owns the handle, which its
    destructor frees."""

    # SAFETY: `_lib` is the DoorLibrary's heap slot (never freed); `_run` is the
    # library's handle, made by the constructor and freed once in `__deinit__`.
    # Neither leaves this file.
    var _lib: UnsafePointer[OwnedDLHandle, MutUntrackedOrigin]
    var _run: _Void

    def __init__(out self, session: DoorSession):
        """A handle from komira_run_new, whose symbol the caller checked is
        there (with those of `run_calls`)."""
        self._lib = session._lib
        # SAFETY: `_lib[]` is the DoorLibrary's slot (never freed); the call
        # takes nothing and returns the handle this DoorRun then owns.
        self._run = session._lib[].call["komira_run_new", _Void]()

    def __deinit__(deinit self):
        # SAFETY: `_run` came from komira_run_new and is freed only here, after
        # every plan call that borrowed it returned.
        self._lib[].call["komira_run_free", NoneType](self._run)

    def cancel(self) raises:
        """Cancel every plan run under this handle, now or later."""
        # SAFETY: the call is passed this DoorRun's live handle.
        var rc = self._lib[].call["komira_run_cancel", Int32](self._run)
        if rc != DOOR_OK:
            raise bad_return(String("komira_run_cancel"), rc, String(RUN_STEP))

    def progress(self) raises -> RunProgress:
        var done: List[UInt64] = [UNWRITTEN]
        var total: List[UInt64] = [UNWRITTEN]
        # SAFETY: the call is passed this DoorRun's live handle and the one
        # slot of each List; both Lists are this call's and are read after it.
        var rc = self._lib[].call["komira_run_progress", Int32](
            self._run, done.unsafe_ptr(), total.unsafe_ptr()
        )
        if rc != DOOR_OK:
            raise bad_return(String("komira_run_progress"), rc, String(RUN_STEP))
        return RunProgress(Int(done[0]), Int(total[0]))


def run_calls() -> List[String]:
    """The calls a DoorRun and `DoorSession.plan_stream_run` make."""
    return [
        "komira_run_new",
        "komira_run_free",
        "komira_run_cancel",
        "komira_run_progress",
        "komira_plan_stream_run",
    ]


struct DoorSession(Movable):
    """One context of a library. Not Copyable: it owns the context, which its
    destructor frees."""

    # SAFETY: `_lib` is the DoorLibrary's heap slot (never freed); `_ctx` is
    # the library's session, made by the constructor and freed once in
    # `__deinit__`. Neither leaves this file.
    var _lib: Pointer[OwnedDLHandle, MutUntrackedOrigin]
    var _ctx: _Void

    def __init__(out self, lib: DoorLibrary) raises:
        """A context from komira_ctx_new; raises when it returns NULL."""
        # SAFETY: komira_ctx_new takes nothing and returns the handle this
        # DoorSession then owns.
        var ctx = lib._lib[].call["komira_ctx_new", _Void]()
        if Int(ctx) == 0:
            raise Error("komira_ctx_new returned NULL")
        self._lib = lib._lib
        self._ctx = ctx

    def __init__(out self, lib: DoorLibrary, workers: Int, memory_budget_bytes: Int) raises:
        """A context from komira_ctx_new_with_options, 0 for either being the
        host's own value; raises when it returns NULL."""
        # SAFETY: the call takes two integers and returns the handle this
        # DoorSession then owns.
        var ctx = lib._lib[].call["komira_ctx_new_with_options", _Void](
            Int64(workers), Int64(memory_budget_bytes)
        )
        if Int(ctx) == 0:
            raise Error(
                String("komira_ctx_new_with_options returned NULL for ") + String(workers)
                + " workers and a budget of " + String(memory_budget_bytes) + " bytes"
            )
        self._lib = lib._lib
        self._ctx = ctx

    def __deinit__(deinit self):
        # SAFETY: `_ctx` came from one of the two komira_ctx_new calls and is freed
        # only here; the library stays open, so the symbol is still mapped.
        self._lib[].call["komira_ctx_free", NoneType](self._ctx)

    def has_symbol(self, name: String) -> Bool:
        # SAFETY: `_lib[]` is the DoorLibrary's slot (never freed).
        return self._lib[].check_symbol(name)

    def counter[symbol: StaticString](self) -> Int64:
        """`int64_t <symbol>(void *ctx)`, whose symbol the caller checked is
        there."""
        # SAFETY: `_lib[]` is the DoorLibrary's slot (never freed); the call is
        # passed this session's live context.
        return self._lib[].call[symbol, Int64](self._ctx)

    def last_error_text(self) -> String:
        """A plan door's `const char *komira_last_error(ctx)`, copied; ""
        for NULL."""
        # SAFETY: `_lib[]` is the DoorLibrary's slot (never freed); `_ctx` is
        # this session's live handle. The result is borrowed text.
        var p = self._lib[].call["komira_last_error", _Bytes](self._ctx)
        if Int(p) == 0:
            return String("")
        # SAFETY: a NUL-terminated string owned by the session, valid until
        # the next call on it; read up to its NUL (or _MAX_ERROR bytes) and
        # copied before anything else is called.
        var out = List[UInt8]()
        var i = 0
        while i < _MAX_ERROR and p[i] != 0:
            out.append(p[i])
            i += 1
        return String(from_utf8_lossy=Span(out))

    def copied_text[symbol: StaticString](self) raises -> String:
        """The text of `int32_t <symbol>(ctx, out, cap, out_len)`, libkomira's
        two-call protocol: a probe for the length, then a fill of exactly that
        many bytes. "" when the probe says there is none. Raises
        PLAN_DOOR_BAD_RETURN and PLAN_DOOR_LENGTH_MISMATCH."""
        var need: List[UInt64] = [0]
        # SAFETY: `need` is this call's List, read after it; the probe's `out`
        # is NULL with `cap` 0, so the library may write only `need[0]`.
        var rc = self._lib[].call[symbol, Int32](self._ctx, _null_bytes(), UInt64(0), need.unsafe_ptr())
        if rc == DOOR_OK:
            return String("")
        if rc != DOOR_ERR_BUFFER_TOO_SMALL:
            raise bad_return(String(symbol), rc, String(PROBE_STEP))
        var n = Int(need[0])
        var text = List[UInt8](length=n, fill=0)
        # SAFETY: `text` holds `n` bytes and `cap` says `n`; both Lists are
        # this call's and are read after it, and the library keeps no pointer.
        rc = self._lib[].call[symbol, Int32](self._ctx, text.unsafe_ptr(), UInt64(n), need.unsafe_ptr())
        if rc != DOOR_OK:
            raise bad_return(String(symbol), rc, String(FILL_STEP))
        if need[0] != UInt64(n):
            raise Error(
                String("PLAN_DOOR_LENGTH_MISMATCH: the probe of ") + String(symbol) + " reported "
                + String(n) + " bytes, the fill reported " + String(need[0])
            )
        return String(from_utf8_lossy=Span(text))

    def path_bytes[symbol: StaticString](self, path: String, mode: Optional[Int32] = None) raises -> PathAnswer:
        """The bytes of `int32_t <symbol>(ctx, path, out, cap, out_len)`, or
        with a `mode` of `int32_t <symbol>(ctx, path, mode, out, cap,
        out_len)`, by the two-call protocol of `copied_text`. A status the
        probe answers other than DOOR_OK (no bytes) and "too small" is an
        answer with no bytes. Raises PLAN_DOOR_BAD_RETURN and
        PLAN_DOOR_LENGTH_MISMATCH for the fill."""
        var c_path = List[UInt8](capacity=path.byte_length() + 1)
        c_path.extend(path.as_bytes())
        c_path.append(0)
        var need: List[UInt64] = [0]
        var rc: Int32
        # SAFETY: `c_path` ends in the NUL appended above and `need` is this
        # call's List; both are read after it. The probe's `out` is NULL with
        # `cap` 0, so the library may write only `need[0]`.
        if mode:
            rc = self._lib[].call[symbol, Int32](
                self._ctx, c_path.unsafe_ptr(), mode.value(), _null_bytes(), UInt64(0), need.unsafe_ptr()
            )
        else:
            rc = self._lib[].call[symbol, Int32](
                self._ctx, c_path.unsafe_ptr(), _null_bytes(), UInt64(0), need.unsafe_ptr()
            )
        if rc != DOOR_ERR_BUFFER_TOO_SMALL:
            return PathAnswer(rc, List[UInt8]())
        var n = Int(need[0])
        var bytes = List[UInt8](length=n, fill=0)
        # SAFETY: `bytes` holds `n` bytes and `cap` says `n`; the three Lists
        # are this call's and are read after it, and the library keeps no
        # pointer.
        if mode:
            rc = self._lib[].call[symbol, Int32](
                self._ctx, c_path.unsafe_ptr(), mode.value(), bytes.unsafe_ptr(), UInt64(n), need.unsafe_ptr()
            )
        else:
            rc = self._lib[].call[symbol, Int32](
                self._ctx, c_path.unsafe_ptr(), bytes.unsafe_ptr(), UInt64(n), need.unsafe_ptr()
            )
        if rc != DOOR_OK:
            raise bad_return(String(symbol), rc, String(FILL_STEP))
        if need[0] != UInt64(n):
            raise Error(
                String("PLAN_DOOR_LENGTH_MISMATCH: the probe of ") + String(symbol) + " reported "
                + String(n) + " bytes, the fill reported " + String(need[0])
            )
        return PathAnswer(DOOR_OK, bytes^)

    def last_error_step(self) -> Int32:
        """libkomira's komira_last_error_step(ctx)."""
        # SAFETY: `_lib[]` is the DoorLibrary's slot (never freed); the call is
        # passed this session's live context.
        return self._lib[].call["komira_last_error_step", Int32](self._ctx)

    def plan_stream(mut self, plan: List[UInt8]) raises -> PlanAnswer:
        """komira_plan_stream: run `plan` and drain the Arrow C stream it
        returns into a Table (every buffer copied), the stream released
        exactly once. Any status but DOOR_OK is an answer with no table.
        Raises PLAN_DOOR_EMPTY_PLAN for an empty plan, before any call, and a
        named error for a library that breaks the call's contract:
        PLAN_DOOR_OUT_TOUCHED_ON_REFUSAL, PLAN_DOOR_OUT_NOT_WRITTEN,
        PLAN_DOOR_STREAM_RELEASED_ON_RETURN, PLAN_DOOR_STREAM_NOT_RELEASED."""
        return self._plan_stream(plan, None)

    def plan_stream_run(mut self, plan: List[UInt8], run: DoorRun) raises -> PlanAnswer:
        """`plan_stream` through komira_plan_stream_run: the plan runs under
        `run`, whose cancel stops it and which counts its segments. A handle
        made through another DoorLibrary is PLAN_DOOR_FOREIGN_RUN: only the
        library that made a handle can read it."""
        if run._lib != self._lib:
            raise Error("PLAN_DOOR_FOREIGN_RUN: the run handle was made through another DoorLibrary than the session's")
        return self._plan_stream(plan, run._run)

    # SAFETY: `run`, when given, is the live handle of a DoorRun its caller
    # borrows for this call; it is passed on once and not kept.
    def _plan_stream(mut self, plan: List[UInt8], run: Optional[_Void]) raises -> PlanAnswer:
        """The body of both: `run` picks the call."""
        _require_plan(plan)
        var name = String("komira_plan_stream_run") if run else String("komira_plan_stream")
        # SAFETY: one heap slot for the ArrowArrayStream, untracked because
        # arrow_ipc's C-stream functions take that origin; freed on
        # every path below. `words` views the same five pointer-sized slots as
        # UInt64s (size asserted next); every `words[i]` and `box[]` below
        # stays inside that one slot.
        var box = unsafe_alloc[CArrowArrayStream](1).unsafe_origin_cast[MutUntrackedOrigin]()
        var words = box.unsafe_bitcast[UInt64]()
        comptime assert size_of[CArrowArrayStream]() == _STREAM_WORDS * 8, "ArrowArrayStream is five pointer slots"
        for i in range(_STREAM_WORDS):
            # SAFETY: the box holds _STREAM_WORDS words (asserted above).
            words[i] = UNWRITTEN
        # SAFETY: `plan`'s buffer is borrowed for this synchronous call; the
        # library copies `len(plan)` bytes and keeps no pointer to them. The
        # box is ours, written by the library only on DOOR_OK.
        var rc: Int32
        if run:
            rc = self._lib[].call["komira_plan_stream_run", Int32](
                self._ctx, plan.unsafe_ptr(), UInt64(len(plan)), run.value(), box
            )
        else:
            rc = self._lib[].call["komira_plan_stream", Int32](
                self._ctx, plan.unsafe_ptr(), UInt64(len(plan)), box
            )
        if rc != DOOR_OK:
            var touched = False
            for i in range(_STREAM_WORDS):
                if words[i] != UNWRITTEN:
                    touched = True
            box.unsafe_free()
            if touched:
                raise Error(
                    String("PLAN_DOOR_OUT_TOUCHED_ON_REFUSAL: ") + name + " returned "
                    + code_name(rc) + " and wrote its out_stream"
                )
            return PlanAnswer(rc, None)
        # DOOR_OK must mean a live stream: every slot written, release set.
        # Calling get_schema through an unwritten slot would jump to the
        # sentinel address.
        var unwritten = False
        for i in range(_STREAM_WORDS):
            if words[i] == UNWRITTEN:
                unwritten = True
        if unwritten:
            box.unsafe_free()
            raise Error(
                String("PLAN_DOOR_OUT_NOT_WRITTEN: ") + name + " returned DOOR_OK and"
                " left out_stream (or a slot of it) as the caller wrote it"
            )
        if box[].is_released():
            box.unsafe_free()
            raise Error(
                String("PLAN_DOOR_STREAM_RELEASED_ON_RETURN: ") + name + " returned"
                " DOOR_OK with a released out_stream (release is NULL)"
            )
        # SAFETY (both calls): on DOOR_OK the library filled the box with a
        # live stream that this call now owns. c_abi_stream_schema calls
        # get_schema and does not release; drain_record_batch_stream calls
        # get_schema and get_next, copies every buffer, and calls the stream's
        # own release callback on every path, the raising ones included.
        var schema: Schema
        try:
            schema = c_abi_stream_schema(
                box.unsafe_bitcast[NoneType](), box[].get_schema, box[].get_last_error
            )
        except e:
            consumer_release_c_stream(box)
            box.unsafe_free()
            raise e^
        var batches: Slab[RecordBatch]
        try:
            batches = drain_record_batch_stream(box)
        except e:
            # SAFETY: the box is still allocated; after the drain it holds the
            # struct the release callback left (only `release` is read).
            var live = not box[].is_released()
            box.unsafe_free()
            if live:
                raise Error(
                    String("PLAN_DOOR_STREAM_NOT_RELEASED: the drain failed and left the stream live: ")
                    + String(e)
                )
            raise e^
        # SAFETY: as above; the box is freed right after this read.
        var released = box[].is_released()
        box.unsafe_free()
        if not released:
            raise Error(
                "PLAN_DOOR_STREAM_NOT_RELEASED: the stream's release callback ran"
                " and left its release slot set"
            )
        return PlanAnswer(DOOR_OK, Table.from_chunks(batches^, schema^))

    def plan_bytes(mut self, plan: List[UInt8], cap: Optional[Int]) raises -> BytesAnswer:
        """komira_plan_bytes: the probe (`out` NULL, `cap` 0) for no `cap`,
        else the fill of a buffer of `cap` bytes made here. Raises
        PLAN_DOOR_EMPTY_PLAN for an empty plan, before the call."""
        _require_plan(plan)
        var len_slot: List[UInt64] = [UNWRITTEN]
        if not cap:
            # SAFETY: `plan` borrowed for the call (the library copies
            # `len(plan)` bytes and keeps no pointer); `out` is NULL with `cap`
            # 0, so the library may write only `len_slot[0]`, which is read
            # after.
            var probed = self._lib[].call["komira_plan_bytes", Int32](
                self._ctx, plan.unsafe_ptr(), UInt64(len(plan)), _null_bytes(), UInt64(0),
                len_slot.unsafe_ptr(),
            )
            return BytesAnswer(probed, len_slot[0], List[UInt8](), False)
        var n = cap.value()
        # `n` bytes for the library, then _GUARD bytes it must not touch.
        var buf = List[UInt8](length=n + _GUARD, fill=_GUARD_BYTE)
        # SAFETY: `buf` holds `n + _GUARD` bytes and `cap` says `n`, so a
        # conforming library writes `buf[0, n)` and `len_slot[0]` only; both
        # Lists are this call's and are read after it.
        var rc = self._lib[].call["komira_plan_bytes", Int32](
            self._ctx, plan.unsafe_ptr(), UInt64(len(plan)), buf.unsafe_ptr(), UInt64(n),
            len_slot.unsafe_ptr(),
        )
        var overran = False
        for i in range(_GUARD):
            if buf[n + i] != _GUARD_BYTE:
                overran = True
        buf.resize(n, 0)
        return BytesAnswer(rc, len_slot[0], buf^, overran)
