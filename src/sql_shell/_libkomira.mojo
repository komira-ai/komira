# FFI-BOUNDARY: libkomira, the engine built as one shared library with a C
# interface (src/so/abi/komira.tsv), opened at run time. This module is the
# only one of the package that holds a foreign pointer; every function the
# rest of the package calls takes and returns Mojo values (a Libkomira, an Int
# context word, byte lists, an arrow Table, a ShellRefusal). Who owns and frees
# each foreign thing:
#
# - The library handle (an OwnedDLHandle): `open_libkomira` puts it in one heap
#   slot that the `Libkomira` owns. `Libkomira.__deinit__` frees the slot's
#   memory and never runs the handle's destructor, so the library is never
#   dlclosed: the release callbacks of the streams it returned are its own
#   code, and on Linux it is linked DF_1_NODELETE because the Mojo standard
#   library's process-wide values must outlive it. Each open adds one
#   reference to the loader's count; nothing takes it back.
# - The context (`void *` from komira_ctx_new_with_options): carried as an
#   Int word by the SqlShell, freed once by `free_context` with
#   komira_ctx_free when the SqlShell is dropped. 0 is NULL and is never
#   freed.
# - WirePlanEnvelope bytes: a List[UInt8] the caller owns, borrowed for the
#   one komira_plan_stream call, dropped after; the library decodes them
#   before it returns and keeps no pointer.
# - Error text (the two-call protocol of komira_last_error): `_last_error`
#   asks for the length into a List[UInt64] it owns, then for the bytes into
#   a List[UInt8] of exactly that length, and copies them into a String. Both
#   lists are dropped when it returns.
# - A run handle (`void *` from komira_run_new, ABI 1.12): made by
#   `stream_plan_run` for one plan, carried as an Int word, freed once with
#   komira_run_free after the call that used it has returned, on every path.
# - The job of native/komira_mojo_run.c (`//src/komira:komira_mojo_run`) that
#   makes the komira_plan_stream_run call on a helper thread: started and
#   joined once by `stream_plan_run`, which keeps the plan bytes, the stream's
#   slot and the run handle alive until the join. The address of
#   komira_plan_stream_run handed to it is the library's, which is never
#   closed.
# - The ArrowArrayStream: `_stream_box` allocates one heap slot (a stack slot
#   is not kept alive across the callbacks, as arrow_ipc's
#   c_data_stream.mojo records for its scratch structs) and writes a released
#   stream into it. The library fills it only on KOMIRA_OK; arrow_ipc's
#   drain_record_batch_stream_table then copies every buffer into a Table and
#   calls the stream's release once, on every path. `stream_plan` frees the
#   slot on every path.
"""The calls of libkomira's C interface the SQL shell makes, behind functions
that take and return Mojo values.

The library is opened by path, or by its file name (`SONAME`) from the
loader's search path. Once opened, its ABI version must be 1.8 or a later 1.x
(`komira_plan_stream` is 1.8), and every call in `calls()` must be there.

After komira_plan_stream returns a status other than KOMIRA_OK, `refusal`
reads the context's last error before any other call on it: its step
(komira_last_error_step) and its message (komira_last_error), which the
library already writes as `<step>: <reason>`.
"""

from std.ffi import OwnedDLHandle, external_call
from std.memory.alloc import unsafe_alloc
from std.sys import CompilationTarget

from arrow.table import Table
from arrow_ipc.c_data_stream import CArrowArrayStream
from arrow_ipc.c_stream_table import drain_record_batch_stream_table

from .interrupt import SigintMark
from .refusal import (
    STEP_BIND,
    STEP_EXECUTE,
    STEP_LOWER,
    STEP_OPTIMIZE,
    STEP_PARSE,
    ShellRefusal,
)

comptime SONAME: StaticString = "libkomira.dylib" if CompilationTarget.is_macos() else "libkomira.so"
"""The library's file name, opened from the loader's search path."""

comptime ABI_MAJOR = 1
comptime ABI_MINOR = 8
"""The oldest ABI the shell can use: 1.8, the version that added
komira_plan_stream."""

comptime RUN_ABI = 1012
"""The ABI (1.12) whose komira_plan_stream_run runs a plan under a run handle
that another thread cancels."""

comptime POLL_MS: Int32 = 50
"""How long the calling thread waits for a run before it asks the SIGINT
latch again."""

comptime KOMIRA_OK = 0
comptime KOMIRA_ERR_BUFFER_TOO_SMALL = -4

comptime LIBKOMIRA_NOT_LOADED = "LIBKOMIRA_NOT_LOADED"
"""The library file cannot be opened."""
comptime LIBKOMIRA_VERSION_UNSUPPORTED = "LIBKOMIRA_VERSION_UNSUPPORTED"
"""The library is not libkomira, reports an ABI the shell cannot use, or lacks
a call the shell makes."""
comptime LIBKOMIRA_CONTEXT_NOT_CREATED = "LIBKOMIRA_CONTEXT_NOT_CREATED"
"""komira_ctx_new_with_options answered NULL: the engine did not start."""
comptime RESULT_NOT_READ = "RESULT_NOT_READ"
"""The library answered KOMIRA_OK and its Arrow stream could not be read."""


def calls() -> List[String]:
    """Every call of the C interface the shell makes, in the order a shell
    makes them first."""
    return [
        "komira_abi_version",
        "komira_ctx_new_with_options",
        "komira_ctx_free",
        "komira_plan_stream",
        "komira_last_error_step",
        "komira_last_error",
    ]


def check_abi_version(path: String, version: Int) raises:
    """Refuses a library whose `komira_abi_version` (major * 1000 + minor) is
    not 1.8 or a later 1.x: LIBKOMIRA_VERSION_UNSUPPORTED, naming both
    versions."""
    if version < 0:
        raise Error(
            String(LIBKOMIRA_VERSION_UNSUPPORTED) + ": libkomira at " + path
            + " reports ABI version " + String(version)
            + ", which is not major * 1000 + minor"
        )
    var major = version // 1000
    var minor = version % 1000
    if major != ABI_MAJOR or minor < ABI_MINOR:
        raise Error(
            String(LIBKOMIRA_VERSION_UNSUPPORTED) + ": libkomira at " + path
            + " has ABI version " + String(major) + "." + String(minor)
            + "; the SQL shell needs " + String(ABI_MAJOR) + "."
            + String(ABI_MINOR) + " or a later " + String(ABI_MAJOR) + ".x"
        )


struct Libkomira(Movable):
    """One opened libkomira: its handle, the path it was opened by, and the
    ABI version it reports. Movable, not Copyable: it owns the handle's slot."""

    # SAFETY: a one-element heap slot written by `open_libkomira` with the
    # library's OwnedDLHandle before any `handle[]` read, and owned by this
    # value alone (it is not Copyable); `__deinit__` frees the slot and never
    # destroys the handle in it, so the library stays loaded. The untracked
    # origin is the slot's: it is no Mojo value's storage.
    var handle: Pointer[OwnedDLHandle, MutUntrackedOrigin]
    var path: String
    var version: Int

    def __init__(
        out self,
        # SAFETY: `handle` must be the one-element heap slot `open_libkomira`
        # allocated and wrote with an opened OwnedDLHandle; nothing else holds
        # it, so its sole ownership moves into this Libkomira, whose
        # `__deinit__` frees the slot exactly once.
        handle: Pointer[OwnedDLHandle, MutUntrackedOrigin],
        var path: String,
        version: Int,
    ):
        self.handle = handle
        self.path = path^
        self.version = version

    def __deinit__(deinit self):
        # SAFETY: the slot was allocated by `open_libkomira` and is freed only
        # here; the OwnedDLHandle in it is left undestroyed on purpose (the
        # header says why).
        self.handle.unsafe_free()


def open_libkomira(path: String) raises -> Libkomira:
    """Opens the library at `path` (a file name is looked up on the loader's
    search path), checks its ABI version, and checks that every call in
    `calls()` is there. Raises LIBKOMIRA_NOT_LOADED (the file cannot be
    opened) or LIBKOMIRA_VERSION_UNSUPPORTED (no `komira_abi_version`, an ABI
    version the shell cannot use, or a call missing). A library that is
    opened and then refused is left loaded."""
    # SAFETY: one heap slot for the handle, untracked because it outlives every
    # Mojo scope here: the Libkomira takes it, or, when the library is refused
    # after it was opened, it is left to the process with the library in it
    # (a library is never dlclosed). Freed at once when the open fails.
    var slot = unsafe_alloc[OwnedDLHandle](1).unsafe_origin_cast[MutUntrackedOrigin]()
    try:
        # SAFETY: `slot` is a fresh one-element allocation, written once here.
        slot.unsafe_write(OwnedDLHandle(path))
    except e:
        slot.unsafe_free()
        raise Error(
            String(LIBKOMIRA_NOT_LOADED) + ": cannot open libkomira at "
            + path + ": " + String(e)
        )
    if not slot[].check_symbol("komira_abi_version"):
        raise Error(
            String(LIBKOMIRA_VERSION_UNSUPPORTED) + ": the library at " + path
            + " has no komira_abi_version, so it is not libkomira"
        )
    var version = Int(slot[].call["komira_abi_version", Int32]())
    check_abi_version(path, version)
    var names = calls()
    for i in range(len(names)):
        ref name = names[i]
        if not slot[].check_symbol(name):
            raise Error(
                String(LIBKOMIRA_VERSION_UNSUPPORTED) + ": libkomira at "
                + path + " has ABI version " + String(version // 1000) + "."
                + String(version % 1000) + " and no symbol " + name
            )
    return Libkomira(slot, path.copy(), version)


def new_context(lib: Libkomira, workers: Int, memory_limit: Int) raises -> Int:
    """A new context of `lib` running `workers` workers within `memory_limit`
    bytes (0 for either is the host's own value), as the Int word of its
    `void *` (komira_ctx_new_with_options). A NULL answer, an engine that did
    not start, is LIBKOMIRA_CONTEXT_NOT_CREATED: there is no context to ask
    why."""
    var ctx = lib.handle[].call["komira_ctx_new_with_options", Int](
        Int64(workers), Int64(memory_limit)
    )
    if ctx == 0:
        raise Error(
            String(LIBKOMIRA_CONTEXT_NOT_CREATED)
            + ": komira_ctx_new_with_options returned NULL for "
            + String(workers) + " workers and a budget of "
            + String(memory_limit) + " bytes"
        )
    return ctx


def free_context(lib: Libkomira, ctx: Int):
    """Frees the context `ctx` of `lib` (komira_ctx_free). Called once per
    context, when its SqlShell is dropped."""
    lib.handle[].call["komira_ctx_free", NoneType](ctx)


def run_calls() -> List[String]:
    """The calls a plan run under a run handle makes, beside `calls()`: there
    in every library of ABI 1.12 or later."""
    return [
        "komira_run_new",
        "komira_run_free",
        "komira_run_cancel",
        "komira_plan_stream_run",
    ]


def can_cancel(lib: Libkomira) -> Bool:
    """Whether `lib` runs a plan under a run handle: its ABI is 1.12 or later
    and every call of `run_calls()` is there."""
    if lib.version < RUN_ABI:
        return False
    var names = run_calls()
    for i in range(len(names)):
        if not lib.handle[].check_symbol(names[i]):
            return False
    return True


def step_name(step: Int) -> String:
    """The library's name of a step number (`komira_last_error_step`): 1
    parse, 2 bind, 3 optimize, 4 lower, 5 execute; `""` for 0 and for a
    number the shell does not know."""
    if step == 1:
        return String(STEP_PARSE)
    if step == 2:
        return String(STEP_BIND)
    if step == 3:
        return String(STEP_OPTIMIZE)
    if step == 4:
        return String(STEP_LOWER)
    if step == 5:
        return String(STEP_EXECUTE)
    return String("")


def _last_error(lib: Libkomira, ctx: Int) raises -> String:
    """The text of komira_last_error for `ctx`, by the two-call protocol: the
    length first, then exactly that many bytes. Bytes that are not UTF-8 are
    replaced. Raises when either call answers a failure, or when the second
    answers another length."""
    var need = List[UInt64](length=1, fill=0)
    # SAFETY: `need` is one UInt64 this frame owns, borrowed for the call,
    # which writes it and keeps no pointer; the read of need[0] below keeps the
    # list alive past the call. The buffer is NULL with a capacity of 0.
    var rc = Int(
        lib.handle[].call["komira_last_error", Int32](
            ctx, Int(0), UInt64(0), need.unsafe_ptr()
        )
    )
    var n = Int(need[0])
    if rc == KOMIRA_OK:
        return String("")
    if rc != KOMIRA_ERR_BUFFER_TOO_SMALL:
        raise Error("komira_last_error returned status " + String(rc))
    var buf = List[UInt8](length=n, fill=0)
    var got = List[UInt64](length=1, fill=0)
    # SAFETY: `buf` holds exactly n bytes and `got` one UInt64, both owned by
    # this frame and borrowed for the call, which writes at most n bytes and
    # keeps no pointer; both are read below, so they live past the call.
    rc = Int(
        lib.handle[].call["komira_last_error", Int32](
            ctx, buf.unsafe_ptr(), UInt64(n), got.unsafe_ptr()
        )
    )
    if rc != KOMIRA_OK:
        raise Error(
            "komira_last_error returned status " + String(rc)
            + " for a buffer of its own length"
        )
    if Int(got[0]) != n:
        raise Error("komira_last_error changed its length between the two calls")
    return String(from_utf8_lossy=Span(buf))


def refusal(lib: Libkomira, ctx: Int, op: String, status: Int) -> ShellRefusal:
    """The refusal of the call `op` of `ctx`, which answered `status`: the
    last error's step and message, read before any other call on the context.
    A message that cannot be read, or an empty one, gives a message that names
    the call and its status."""
    var step = step_name(
        Int(lib.handle[].call["komira_last_error_step", Int32](ctx))
    )
    var text: String
    try:
        text = _last_error(lib, ctx)
    except e:
        return ShellRefusal.from_library(
            step,
            op + " failed with status " + String(status)
            + "; its last error could not be read: " + String(e),
        )
    if text == "":
        return ShellRefusal.from_library(
            step, op + " failed with status " + String(status) + " and no message"
        )
    return ShellRefusal.from_library(step, text)


def _stream_box() -> Pointer[CArrowArrayStream, MutUntrackedOrigin]:
    # SAFETY: one heap slot for the ArrowArrayStream, untracked because it is
    # no Mojo value's storage; it is written here with a released stream
    # (release NULL), read only through `box[]` by stream_plan, and freed by
    # it on every path.
    var box = unsafe_alloc[CArrowArrayStream](1).unsafe_origin_cast[MutUntrackedOrigin]()
    box.unsafe_write(CArrowArrayStream())
    return box


def stream_plan(
    lib: Libkomira, ctx: Int, plan: List[UInt8]
) raises ShellRefusal -> Table:
    """Runs the WirePlanEnvelope bytes `plan` in `ctx` (komira_plan_stream)
    and reads its answer into a Table, every buffer copied and the stream
    released. The library's refusal is raised as `refusal` reads it; an
    answer that cannot be read is RESULT_NOT_READ, with no step."""
    # The library refuses a NULL plan even when it is empty, and an empty list
    # may hold no buffer: one byte is kept past the end of the bytes.
    var bytes = plan.copy()
    bytes.append(0)
    var box = _stream_box()
    # SAFETY: `bytes` is a list this frame owns, borrowed for the call (the
    # library decodes it before it returns and keeps no pointer); its length is
    # read after the call so it lives past it. The box is ours; the library
    # writes it only on KOMIRA_OK.
    var rc = Int(
        lib.handle[].call["komira_plan_stream", Int32](
            ctx, bytes.unsafe_ptr(), UInt64(len(plan)), box
        )
    )
    _ = len(bytes)
    return _read_stream(lib, ctx, "komira_plan_stream", rc, box)


# SAFETY: `box` is the slot `_stream_box` allocated for one call, owned by the
# caller until it is passed here; this function frees it exactly once, on
# every path, and the caller never touches it again.
def _read_stream(
    lib: Libkomira, ctx: Int, op: String, rc: Int, box: Pointer[CArrowArrayStream, MutUntrackedOrigin]
) raises ShellRefusal -> Table:
    """The Table of the stream `op` wrote into `box` when it answered `rc`, or
    its refusal; `box` is freed on every path."""
    if rc != KOMIRA_OK:
        box.unsafe_free()
        raise refusal(lib, ctx, op, rc)
    try:
        # SAFETY: on KOMIRA_OK the box holds a stream this call owns; the drain
        # copies every buffer and calls its release once, on every path.
        var table = drain_record_batch_stream_table(box[])
        box.unsafe_free()
        return table^
    except e:
        box.unsafe_free()
        raise ShellRefusal.from_library(
            String(""),
            String(RESULT_NOT_READ) + ": the result could not be read: "
            + String(e),
        )


def stream_plan_run(
    lib: Libkomira, ctx: Int, plan: List[UInt8], mark: SigintMark
) raises ShellRefusal -> Table:
    """Runs `plan` as `stream_plan` does, under a new run handle, on a helper
    thread, while this thread waits for it POLL_MS milliseconds at a time
    and cancels the handle once a SIGINT came after `mark`. A
    cancelled run is the library's refusal (`QUERY_CANCELLED: execute: ...`);
    a run that answered before the cancel landed answers. `lib` must be one
    `can_cancel` takes."""
    # The library refuses a NULL plan even when it is empty, and an empty list
    # may hold no buffer: one byte is kept past the end of the bytes.
    var bytes = plan.copy()
    bytes.append(0)
    var run = lib.handle[].call["komira_run_new", Int]()
    var box = _stream_box()
    # SAFETY: the address of the library's komira_plan_stream_run, which
    # can_cancel checked is there; the library is never closed, so it stays
    # valid. It is only handed to the job, which calls it with the C signature
    # of src/so/abi/komira.tsv.
    var call = lib.handle[].get_symbol[NoneType]("komira_plan_stream_run")
    # SAFETY: the job borrows the bytes' buffer, the box and the handle, all
    # owned by this frame and kept until komira_mojo_run_finish has joined the
    # job's thread below; `bytes` is read after the join, so it lives past it.
    var job = external_call["komira_mojo_run_start", Int](
        call, ctx, bytes.unsafe_ptr(), UInt64(len(plan)), run, box
    )
    var cancelled = False
    while external_call["komira_mojo_run_wait", Int32](job, POLL_MS) == 0:
        if not cancelled and mark.since() > 0:
            _ = lib.handle[].call["komira_run_cancel", Int32](run)
            cancelled = True
    var rc = Int(external_call["komira_mojo_run_finish", Int32](job))
    _ = len(bytes)
    lib.handle[].call["komira_run_free", NoneType](run)
    return _read_stream(lib, ctx, "komira_plan_stream_run", rc, box)
