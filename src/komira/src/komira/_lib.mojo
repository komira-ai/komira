# FFI-BOUNDARY: libkomira, the engine built as one shared library with a C
# interface (src/so/abi/komira.tsv), and the C library's getcwd(3). This module
# is the only one of the package that holds a foreign pointer; every function
# the rest of the package calls takes and returns Mojo values (a Library, an
# Int context word, Strings, byte lists, an arrow Table). Who owns and frees
# each foreign thing:
#
# - The library handle (an OwnedDLHandle): `open_library` puts it in one heap
#   slot that the `Library` owns. `Library.__deinit__` frees the slot's memory
#   and never runs the handle's destructor, so the library is never dlclosed:
#   the release callbacks of the streams it returned are its own code, and on
#   Linux it is linked DF_1_NODELETE because the Mojo standard library's
#   process-wide values must outlive it. Each open adds one reference to the
#   loader's count; nothing takes it back.
# - The context (`void *` from komira_ctx_new or komira_ctx_new_with_options):
#   carried as an Int word by the Session, freed once by `free_context` with
#   komira_ctx_free when the Session is dropped. 0 is NULL and is never freed.
# - C strings (a Parquet, CSV or JSON path): `c_string` copies the Mojo String
#   into a List[UInt8] with a NUL after it; the caller keeps the list alive
#   across the one call, and drops it after. The library copies what it keeps.
# - WirePlanEnvelope bytes: a List[UInt8] the caller owns,
#   borrowed for the one komira_plan_stream call,
#   dropped after; the library copies or decodes them before it returns.
# - WireParquetSource and WireScanBinding bytes (the two-call protocol of
#   komira_parquet_source, komira_csv_binding and komira_json_binding):
#   `_source_bytes` asks for the length into a List[UInt64] it owns, with an
#   empty List[UInt8] and a capacity of 0, then for the bytes into a
#   List[UInt8] of exactly that length, which it returns.
# - Credential names, field values and a source's WireBoundSource bytes (the
#   calls komira_credential_add, _set and _seal and komira_bind_source): a
#   NUL-ended copy of the name, an Int32 slot for the id the library writes, and
#   a List[UInt8] of the value or the bytes, each owned by the calling frame and
#   borrowed for the one call; the library copies what it keeps. WireParquetSource
#   bytes of komira_bound_source: `bound_source` asks as `_source_bytes` does.
# - Error text and code (the two-call protocol of komira_last_error and
#   komira_last_error_code): `_two_call` asks for the length into a List[UInt64]
#   it owns, then for the bytes into a List[UInt8] of exactly that length, and
#   copies them into a String. Both lists are dropped when it returns.
# - The ArrowArrayStream: `_stream_box` allocates one heap slot (a stack slot is not
#   kept alive across the callbacks, as arrow_ipc's c_data_stream.mojo records
#   for its scratch structs) and writes a released stream into it. The library
#   fills it only on KOMIRA_OK; arrow_ipc's drain_record_batch_stream_table then
#   copies every buffer into a Table and calls the stream's release once, on
#   every path. `_read_stream`, which `run_plan` calls, frees the
#   slot on every path.
# - getcwd's buffer: a List[UInt8] this frame owns, borrowed for the one call.
# - A run handle (`void *` from komira_run_new, never NULL): carried as an Int
#   word by `_Running`, which makes one per plan and frees it with
#   komira_run_free in `close`, once the call given it has returned. A
#   query handle (query.mojo's InProcessQuery) holds one `_Running` and its
#   Session, and closes the run before the Session frees the context.
# - The run's job (`void *` from komira_mojo_run_start in
#   native/komira_mojo_run.c): it holds the address of komira_plan_stream_run
#   (looked up with `get_symbol`, valid while the library is loaded, which is
#   for good) and borrows the context, the plan's bytes, the handle and the
#   stream's slot, all of which `_Running` owns and keeps alive until
#   komira_mojo_run_finish has joined the job's thread and freed the job.
# - The SIGINT latch of native/komira_mojo_run.c: taken with a ticket before
#   the job starts and given back on every path; it holds no Mojo memory.
"""The calls of libkomira's C interface the package makes, behind functions that
take and return Mojo values, and the checks made before the library is used.

The library is opened by name, `libkomira.so` on Linux and `libkomira.dylib`
on macOS, from the loader's search path: one file on both platforms, which
the installed package puts in the environment's `lib/`. Before it is opened, on Linux x86_64,
the CPU is checked against x86-64-v3, the level the library is built for; a path
in a directory with a `VARIANTS` manifest opens the level of it this CPU runs. After
it is opened, its ABI version must be 1.11 or a later 1.x (`komira_parquet_source`
is 1.11; `komira_csv_binding` and `komira_json_binding` are 1.1), and every call
this package makes must be there.

A frame over a `files` source also needs komira_credential_add, _set and _seal
(1.2), komira_bind_source (1.14) and komira_bound_source (1.15): a library of
ABI 1.15 or later must have them (`files_calls`); an older one opens as before
and refuses such a frame, before anything is sealed (`check_files_abi`).

On a library of ABI 1.12 or later, a plan runs under a run handle
(`_Running`): komira_plan_stream_run on a helper thread, while the calling
thread waits for it, reads the handle's progress for a `Progress`
(`run_plan_reporting`), and cancels the handle when the callback raises or
when a SIGINT (Ctrl-C) came, then raises that. Only the loop that calls the
callback is generic over it; the rest is compiled once. komira_run_new, komira_run_free, komira_run_cancel,
komira_run_progress and komira_plan_stream_run must be there in such a
library (`run_calls`). On a 1.11 library a plan runs with komira_plan_stream,
which cannot be interrupted, and a `Progress` is refused.

After a call returns a status other than KOMIRA_OK, `refusal` reads the three
last-error calls of the context before any other call on it, and makes the
KomiraError: the message from komira_last_error, the code from
komira_last_error_code, the step from komira_last_error_step, and the stage from
komira_error's `stage_of`.
"""

from std.ffi import OwnedDLHandle, external_call
from std.memory.alloc import unsafe_alloc
from std.sys import CompilationTarget

from arrow.table import Table
from arrow_ipc.c_data_stream import CArrowArrayStream, consumer_release_c_stream
from arrow_ipc.c_stream_table import drain_record_batch_stream_table
from komira_error import (
    ARGUMENT_INVALID,
    CONTEXT_NOT_CREATED,
    CPU_UNSUPPORTED,
    KomiraError,
    LIBRARY_NOT_LOADED,
    LIBRARY_VERSION_UNSUPPORTED,
    RESULT_NOT_READ,
    Stage,
    stage_of,
)

from .progress import Progress
from ._variants import variant_file

comptime SONAME: StaticString = "libkomira.dylib" if CompilationTarget.is_macos() else "libkomira.so"
"""The library's file name, opened from the loader's search path."""

comptime CPUINFO: StaticString = "/proc/cpuinfo"
"""Where Linux lists the CPU's features."""

comptime ABI_MAJOR = 1
comptime ABI_MINOR = 11
"""The oldest ABI this package can use: 1.11, the version that added
komira_parquet_source."""

comptime KOMIRA_OK = 0
comptime KOMIRA_ERR_BUFFER_TOO_SMALL = -4
# komira_parquet_source: partition columns when every file has the same keys.
comptime KOMIRA_HIVE_AUTO: Int32 = 0

# The calls that answer a source's bytes by the two-call protocol
# (`_source_bytes`).
comptime PARQUET_SOURCE = 0
comptime CSV_BINDING = 1
comptime JSON_BINDING = 2


def calls() -> List[String]:
    """Every call of the C interface this package makes, in the order a
    session makes them first."""
    return [
        "komira_abi_version",
        "komira_ctx_new",
        "komira_ctx_new_with_options",
        "komira_ctx_free",
        "komira_last_error",
        "komira_last_error_code",
        "komira_last_error_step",
        "komira_parquet_source",
        "komira_csv_binding",
        "komira_json_binding",
        "komira_plan_stream",
    ]


comptime PLAN_RUN_MINOR = 12
"""The ABI minor that added komira_plan_stream_run: a plan runs under a run
handle on a library of this minor or later."""

comptime FILES_MINOR = 15
"""The ABI minor that added komira_bound_source, the last call a `files` source
needs: a frame over one reads on a library of this minor or later."""

comptime KOMIRA_BIND_SESSION: Int32 = 1
"""The scope of a credential and of a bound source: the session's own."""

comptime POLL_MS: Int32 = 50
"""How long the calling thread waits for a plan's run before it reads the
run's progress and looks for a SIGINT."""

comptime QUERY_CANCELLED: StaticString = "QUERY_CANCELLED"
"""The library's code of a cancelled run, which a Ctrl-C's refusal carries
too."""

comptime INTERRUPTED: StaticString = "QUERY_CANCELLED: execute: Ctrl-C (SIGINT) cancelled the run"
"""The message of the KomiraError a run stopped by a SIGINT raises."""


def run_calls() -> List[String]:
    """The calls a library of ABI 1.12 or later must have besides `calls()`:
    the run handle and the plan's run under one."""
    return [
        "komira_run_new",
        "komira_run_free",
        "komira_run_cancel",
        "komira_run_progress",
        "komira_plan_stream_run",
    ]


def files_calls() -> List[String]:
    """The calls a library of ABI 1.15 or later must have besides `calls()`: the
    sealing of a credential (1.2), and the binding of a source (1.14) and the
    answer of its Parquet source (1.15). An older library is opened without
    them, and refuses a frame over a `files` source when it is run."""
    return [
        "komira_credential_add",
        "komira_credential_set",
        "komira_credential_seal",
        "komira_bind_source",
        "komira_bound_source",
    ]


def x86_64_v3_flags() -> List[String]:
    """The CPU flags of x86-64-v3, as Linux's /proc/cpuinfo spells them on its
    `flags` line: x86-64-v2's SSE3 (`pni`), SSSE3, CMPXCHG16B (`cx16`), SSE4.1,
    SSE4.2, POPCNT and LAHF/SAHF (`lahf_lm`), then x86-64-v3's own AVX, AVX2,
    BMI1, BMI2, F16C, FMA, LZCNT (`abm`) and MOVBE. A refusal names the missing
    ones in this order, as the Python package does."""
    return [
        "pni",
        "ssse3",
        "cx16",
        "sse4_1",
        "sse4_2",
        "popcnt",
        "lahf_lm",
        "avx",
        "avx2",
        "bmi1",
        "bmi2",
        "f16c",
        "fma",
        "abm",
        "movbe",
    ]


def _words(text: String) -> List[String]:
    """The words of `text`, split at spaces and tabs."""
    var spaced = text.replace("\t", " ")
    var parts = spaced.split(" ")
    var out = List[String]()
    for i in range(len(parts)):
        var w = String(parts[i])
        if w != "":
            out.append(w)
    return out^


def _has(words: List[String], word: String) -> Bool:
    for i in range(len(words)):
        if words[i] == word:
            return True
    return False


def missing_cpu_flags(cpuinfo: String) -> List[String]:
    """The flags of x86-64-v3 that not every processor of `cpuinfo` (the text
    of /proc/cpuinfo) lists on its `flags` line. A thread may run on any of
    them. A text with no `flags` line lists none, so every flag is missing."""
    var lines = cpuinfo.split("\n")
    var processors = List[List[String]]()
    for i in range(len(lines)):
        var line = String(lines[i])
        var colon = line.find(":").or_else(-1)
        if colon < 0:
            continue
        var key = _words(String(line[byte=:colon]))
        if len(key) != 1 or key[0] != "flags":
            continue
        processors.append(_words(String(line[byte = colon + 1 :])))
    var wanted = x86_64_v3_flags()
    var missing = List[String]()
    for i in range(len(wanted)):
        var everywhere = len(processors) != 0
        for p in range(len(processors)):
            if not _has(processors[p], wanted[i]):
                everywhere = False
        if not everywhere:
            missing.append(wanted[i])
    return missing^


def check_cpu_flags(cpuinfo_path: String) raises KomiraError:
    """Refuses a CPU without the flags of x86-64-v3, read from `cpuinfo_path`:
    CPU_UNSUPPORTED naming the missing flags, or LIBRARY_NOT_LOADED when the
    file cannot be read."""
    var text: String
    try:
        with open(cpuinfo_path, "r") as f:
            text = f.read()
    except e:
        raise KomiraError(
            Stage.SETUP,
            String("cannot read the CPU flags from ")
            + cpuinfo_path
            + ", so it is not known whether this CPU implements x86-64-v3, which libkomira for Linux x86_64 needs: "
            + String(e),
            code=String(LIBRARY_NOT_LOADED),
        )
    var missing = missing_cpu_flags(text)
    if len(missing) != 0:
        raise KomiraError(
            Stage.SETUP,
            String("libkomira for Linux x86_64 needs an x86-64-v3 CPU (Haswell or newer); this CPU lacks ")
            + ", ".join(missing)
            + " (the flags "
            + cpuinfo_path
            + " lists)",
            code=String(CPU_UNSUPPORTED),
        )


def check_cpu() raises KomiraError:
    """On Linux x86_64, `check_cpu_flags` over /proc/cpuinfo; elsewhere nothing
    is read and nothing is refused (macOS on Apple silicon has no level to
    check)."""
    comptime if CompilationTarget.is_linux() and CompilationTarget.is_x86():
        check_cpu_flags(String(CPUINFO))


def check_abi_version(path: String, version: Int) raises KomiraError:
    """Refuses a library whose `komira_abi_version` (major * 1000 + minor) is
    not 1.11 or a later 1.x: LIBRARY_VERSION_UNSUPPORTED, naming both
    versions."""
    if version < 0:
        raise KomiraError(
            Stage.SETUP,
            String("libkomira at ") + path + " reports ABI version " + String(version)
            + ", which is not major * 1000 + minor",
            code=String(LIBRARY_VERSION_UNSUPPORTED),
        )
    var major = version // 1000
    var minor = version % 1000
    if major != ABI_MAJOR or minor < ABI_MINOR:
        raise KomiraError(
            Stage.SETUP,
            String("libkomira at ") + path + " has ABI version " + String(major) + "." + String(minor)
            + "; this package needs " + String(ABI_MAJOR) + "." + String(ABI_MINOR)
            + " or a later " + String(ABI_MAJOR) + ".x",
            code=String(LIBRARY_VERSION_UNSUPPORTED),
        )


struct Library(Movable):
    """One opened libkomira: its handle, the path it was opened by, and the ABI
    version it reports. Movable, not Copyable: it owns the handle's slot."""

    # SAFETY: a one-element heap slot written by `open_library` with the
    # library's OwnedDLHandle before any `handle[]` read, and owned by this
    # value alone (it is not Copyable); `__deinit__` frees the slot and never
    # destroys the handle in it, so the library stays loaded. The untracked
    # origin is the slot's: it is no Mojo value's storage.
    var handle: Pointer[OwnedDLHandle, MutUntrackedOrigin]
    var path: String
    var version: Int

    def __init__(out self, handle: Pointer[OwnedDLHandle, MutUntrackedOrigin], var path: String, version: Int):
        self.handle = handle
        self.path = path^
        self.version = version

    def __deinit__(deinit self):
        # SAFETY: the slot was allocated by `open_library` and is freed only
        # here; the OwnedDLHandle in it is left undestroyed on purpose (the
        # header says why).
        self.handle.unsafe_free()


def open_library(name: String, cpuinfo_path: String = String(CPUINFO)) raises KomiraError -> Library:
    """Checks the CPU, opens the library at `name` (a file name is looked up on
    the loader's search path; in a directory with a `VARIANTS` manifest, the
    variant `variant_file` picks by `cpuinfo_path`), checks its ABI version and
    that every call in `calls()` is there. Raises a KomiraError at stage SETUP:
    CPU_UNSUPPORTED, LIBRARY_NOT_LOADED (the file cannot be opened) or
    LIBRARY_VERSION_UNSUPPORTED (no `komira_abi_version`, an ABI version this
    package cannot use, or a call missing). A library that is opened and then
    refused is left loaded."""
    var chosen = variant_file(name, cpuinfo_path)
    if not chosen:
        check_cpu()
    var path = chosen.or_else(name.copy())
    # SAFETY: one heap slot for the handle, untracked because it outlives every
    # Mojo scope here: the Library takes it, or, when the library is refused
    # after it was opened, it is left to the process with the library in it
    # (a library is never dlclosed). Freed at once when the open fails.
    var slot = unsafe_alloc[OwnedDLHandle](1).unsafe_origin_cast[MutUntrackedOrigin]()
    try:
        # SAFETY: `slot` is a fresh one-element allocation, written once here.
        slot.unsafe_write(OwnedDLHandle(path))
    except e:
        slot.unsafe_free()
        raise KomiraError(
            Stage.SETUP,
            String("cannot open libkomira at ") + path + ": " + String(e),
            code=String(LIBRARY_NOT_LOADED),
        )
    if not slot[].check_symbol("komira_abi_version"):
        raise KomiraError(
            Stage.SETUP,
            String("the library at ") + path + " has no komira_abi_version, so it is not libkomira",
            code=String(LIBRARY_VERSION_UNSUPPORTED),
        )
    var version = Int(slot[].call["komira_abi_version", Int32]())
    check_abi_version(path, version)
    var names = calls()
    if version % 1000 >= PLAN_RUN_MINOR:
        names.extend(run_calls())
    if version % 1000 >= FILES_MINOR:
        names.extend(files_calls())
    for i in range(len(names)):
        ref name = names[i]
        if not slot[].check_symbol(name):
            raise KomiraError(
                Stage.SETUP,
                String("libkomira at ") + path + " has ABI version " + String(version // 1000) + "."
                + String(version % 1000) + " and no symbol " + name,
                code=String(LIBRARY_VERSION_UNSUPPORTED),
            )
    return Library(slot, path.copy(), version)


def check_option(what: String, value: Optional[Int]) raises KomiraError -> Int:
    """The value the C call takes for a session option: 0 (the host's own
    value) for none, else the value, which must be at least 1
    (ARGUMENT_INVALID)."""
    if not value:
        return 0
    var v = value.value()
    if v < 1:
        raise KomiraError(
            Stage.SETUP,
            what + " must be at least 1, not " + String(v),
            code=String(ARGUMENT_INVALID),
        )
    return v


def new_context(lib: Library, threads: Int, memory_limit: Int) raises KomiraError -> Int:
    """A new context of `lib`, as the Int word of its `void *`: komira_ctx_new
    when both options are 0 (the host's own values), else
    komira_ctx_new_with_options. A NULL answer, an engine that did not start,
    is CONTEXT_NOT_CREATED: there is no context to ask why."""
    var ctx: Int
    if threads == 0 and memory_limit == 0:
        ctx = lib.handle[].call["komira_ctx_new", Int]()
        if ctx == 0:
            raise KomiraError(Stage.SETUP, "komira_ctx_new returned NULL", code=String(CONTEXT_NOT_CREATED))
        return ctx
    ctx = lib.handle[].call["komira_ctx_new_with_options", Int](Int64(threads), Int64(memory_limit))
    if ctx == 0:
        raise KomiraError(
            Stage.SETUP,
            String("komira_ctx_new_with_options returned NULL for ") + String(threads)
            + " workers and a budget of " + String(memory_limit) + " bytes",
            code=String(CONTEXT_NOT_CREATED),
        )
    return ctx


def free_context(lib: Library, ctx: Int):
    """Frees the context `ctx` of `lib` (komira_ctx_free). Called once per
    context, when its Session is dropped."""
    lib.handle[].call["komira_ctx_free", NoneType](ctx)


def c_string(what: String, value: String) raises KomiraError -> List[UInt8]:
    """The bytes of `value` with a NUL after them, for a `const char *`
    argument. A value that holds a NUL byte is refused (ARGUMENT_INVALID), as
    the library would read only the text before it."""
    var bytes = value.as_bytes()
    var out = List[UInt8](capacity=len(bytes) + 1)
    for b in bytes:
        if b == 0:
            raise KomiraError(Stage.SETUP, what + " holds a NUL byte", code=String(ARGUMENT_INVALID))
        out.append(b)
    out.append(0)
    return out^


def step_name(step: Int) -> Optional[String]:
    """The library's name of a step number (`komira_last_error_step`): 1
    parse, 2 bind, 3 optimize, 4 lower, 5 execute; none for 0 and for a number
    this package does not know."""
    if step == 1:
        return String("parse")
    if step == 2:
        return String("bind")
    if step == 3:
        return String("optimize")
    if step == 4:
        return String("lower")
    if step == 5:
        return String("execute")
    return None


def _two_call[symbol: StaticString](lib: Library, ctx: Int) raises -> String:
    """The text of `symbol` (komira_last_error or komira_last_error_code) for
    `ctx`, by the two-call protocol: the length first, then exactly that many
    bytes. Bytes that are not UTF-8 are replaced. Raises when either call
    answers a failure, or when the second answers another length."""
    var need = List[UInt64](length=1, fill=0)
    # SAFETY: `need` is one UInt64 this frame owns, borrowed for the call,
    # which writes it and keeps no pointer; the read of need[0] below keeps the
    # list alive past the call. The buffer is NULL with a capacity of 0.
    var rc = Int(lib.handle[].call[symbol, Int32](ctx, Int(0), UInt64(0), need.unsafe_ptr()))
    var n = Int(need[0])
    if rc == KOMIRA_OK:
        return String("")
    if rc != KOMIRA_ERR_BUFFER_TOO_SMALL:
        raise Error(String(symbol) + " returned status " + String(rc))
    var buf = List[UInt8](length=n, fill=0)
    var got = List[UInt64](length=1, fill=0)
    # SAFETY: `buf` holds exactly n bytes and `got` one UInt64, both owned by
    # this frame and borrowed for the call, which writes at most n bytes and
    # keeps no pointer; both are read below, so they live past the call.
    rc = Int(lib.handle[].call[symbol, Int32](ctx, buf.unsafe_ptr(), UInt64(n), got.unsafe_ptr()))
    if rc != KOMIRA_OK:
        raise Error(String(symbol) + " returned status " + String(rc) + " for a buffer of its own length")
    if Int(got[0]) != n:
        raise Error(String(symbol) + " changed its length between the two calls")
    return String(from_utf8_lossy=Span(buf))


def refusal(lib: Library, ctx: Int, op: String, status: Int) -> KomiraError:
    """The KomiraError of the call `op` of `ctx`, which answered `status`: the
    last error's step, text and code, read before any other call on the
    context. A text that cannot be read, or an empty one, gives a message that
    names the call and its status."""
    var step = step_name(Int(lib.handle[].call["komira_last_error_step", Int32](ctx)))
    var text: String
    var code: Optional[String] = None
    try:
        text = _two_call["komira_last_error"](lib, ctx)
        var c = _two_call["komira_last_error_code"](lib, ctx)
        if c != "":
            code = c^
    except e:
        return KomiraError(
            stage_of(step, None),
            op + " failed with status " + String(status) + "; its last error could not be read: " + String(e),
            step=step^,
            status=status,
        )
    var stage = stage_of(step, code)
    if text == "":
        return KomiraError(stage, op + " failed with status " + String(status) + " and no message", code=code^, step=step^, status=status)
    return KomiraError(stage, text^, code=code^, step=step^, status=status)


def _stream_box() -> Pointer[CArrowArrayStream, MutUntrackedOrigin]:
    # SAFETY: one heap slot for the ArrowArrayStream, untracked because it is
    # no Mojo value's storage; it is written here with a released stream
    # (release NULL), read only through `box[]` by _read_stream, and freed by
    # it on every path.
    var box = unsafe_alloc[CArrowArrayStream](1).unsafe_origin_cast[MutUntrackedOrigin]()
    box.unsafe_write(CArrowArrayStream())
    return box


def runs_plans(lib: Library) -> Bool:
    """Whether `lib` runs a plan under a run handle (ABI 1.12 or later)."""
    return lib.version % 1000 >= PLAN_RUN_MINOR


def run_plan(lib: Library, ctx: Int, plan: List[UInt8]) raises KomiraError -> Table:
    """Runs the WirePlanEnvelope bytes `plan` in `ctx` and reads its answer
    into a Table, every buffer copied and the stream released: under a run
    handle on a library of ABI 1.12 or later (`_Running`, so a Ctrl-C cancels
    it), with komira_plan_stream on an older one."""
    if runs_plans(lib):
        var running = _Running(lib, ctx, plan)
        while not running.step(lib):
            pass
        running.finish(lib)
        return running.close(lib, ctx)
    # The library refuses a NULL plan even when it is empty, and an empty list
    # may hold no buffer: one byte is kept past the end of the bytes.
    var bytes = plan.copy()
    bytes.append(0)
    var box = _stream_box()
    # SAFETY: `bytes` is a list this frame owns, borrowed for the call (the
    # library decodes it before it returns and keeps no pointer); its length is
    # read after the call so it lives past it. The box is ours; the library
    # writes it only on KOMIRA_OK.
    var rc = Int(lib.handle[].call["komira_plan_stream", Int32](ctx, bytes.unsafe_ptr(), UInt64(len(plan)), box))
    _ = len(bytes)
    return _read_stream(lib, ctx, "komira_plan_stream", rc, box)


def run_plan_reporting[
    P: Progress
](lib: Library, ctx: Int, plan: List[UInt8], mut progress: P) raises KomiraError -> Table:
    """`run_plan` with its progress given to `progress`: each reading of the
    run that differs from the one before (the first compared is (0, 0)), on
    this thread, and once the run answered, its last reading if that was not
    yet given. A KomiraError `progress` raises cancels the run and is raised
    once the call returned. A library older than ABI 1.12 has no run handle to
    read it from: LIBRARY_VERSION_UNSUPPORTED, before the plan is given to it.

    The loop is the only part of a run that depends on `P`: what it does with
    the job, the handle and SIGINT is `_Running`'s, compiled once."""
    if not runs_plans(lib):
        raise KomiraError(
            Stage.SETUP,
            String("komira_plan_stream_run needs libkomira ABI version ") + String(ABI_MAJOR) + "."
            + String(PLAN_RUN_MINOR) + "; the library at " + lib.path + " is " + String(lib.version // 1000) + "."
            + String(lib.version % 1000),
            code=String(LIBRARY_VERSION_UNSUPPORTED),
        )
    var running = _Running(lib, ctx, plan)
    while not running.step(lib):
        if running.changed:
            try:
                progress(running.seen.done, running.seen.total)
            except e:
                running.stopped_by(lib, e^)
                break
    running.finish(lib)
    if running.changed:
        try:
            progress(running.seen.done, running.seen.total)
        except e:
            running.stopped_by(lib, e^)
    return running.close(lib, ctx)


@fieldwise_init
struct _Reading(Copyable, ImplicitlyCopyable):
    """A run's (done, total) plan segments."""

    var done: Int
    var total: Int

    def same(self, other: _Reading) -> Bool:
        return self.done == other.done and self.total == other.total


def _reading(lib: Library, run: Int) -> _Reading:
    """The run handle's progress (komira_run_progress, which answers KOMIRA_OK
    for a handle that is not NULL, as komira_run_new's never is)."""
    var done = List[UInt64](length=1, fill=0)
    var total = List[UInt64](length=1, fill=0)
    # SAFETY: `done` and `total` each hold one UInt64 this frame owns, borrowed
    # for the call, which writes each once and keeps no pointer; both are read
    # below, so the lists live past the call.
    _ = lib.handle[].call["komira_run_progress", Int32](run, done.unsafe_ptr(), total.unsafe_ptr())
    return _Reading(Int(done[0]), Int(total[0]))


def _interrupted() -> KomiraError:
    """The KomiraError of a run a SIGINT stopped."""
    return KomiraError(
        Stage.RUNTIME, String(INTERRUPTED), code=String(QUERY_CANCELLED), step=String("execute")
    )


struct _Running(Movable):
    """One plan run by komira_plan_stream_run under a new run handle, on a
    helper thread (native/komira_mojo_run.c), with the SIGINT latch taken
    unless `latch` is False (a query handle's run, which only `cancel` stops).

    Made by `__init__`; then `step` until it answers True, `finish` once, and
    `close` once, which gives back the latch, frees the handle and reads the
    answer as run_plan does, or raises why the run stopped. The calling thread
    wakes every POLL_MS milliseconds while the run runs (`step`): it reads the
    run's progress and keeps it in `seen`, with `changed` saying whether it
    differs from the reading before, and cancels the run when a SIGINT came
    since the run started (unless SIGINT was ignored then) or a caller gave
    `stopped_by` an error. Once the call returned, its answer, if it made one,
    is released and that error is raised: the caller's, or for a SIGINT
    QUERY_CANCELLED at stage RUNTIME with the message INTERRUPTED, whatever
    the call answered."""

    var bytes: List[UInt8]
    var run: Int
    var box: Pointer[CArrowArrayStream, MutUntrackedOrigin]
    var ticket: Int64
    var job: Int
    var status: Int
    var stop: Optional[KomiraError]
    var seen: _Reading
    var changed: Bool

    def __init__(out self, lib: Library, ctx: Int, plan: List[UInt8], latch: Bool = True):
        # Without `latch` the ticket is -1, which no SIGINT reaches. The library
        # refuses a NULL plan even when it is empty, and an empty list may hold
        # no buffer: one byte is kept past the end of the bytes.
        self.bytes = plan.copy()
        self.bytes.append(0)
        self.run = lib.handle[].call["komira_run_new", Int]()
        # SAFETY: the stream's slot from `_stream_box`, owned by this run
        # until `close` frees it, on every path.
        self.box = _stream_box()
        self.status = KOMIRA_OK
        self.stop = Optional[KomiraError](None)
        self.seen = _Reading(0, 0)
        self.changed = False
        # SAFETY: the address of the library's komira_plan_stream_run, which
        # open_library checked is there; the library is never closed, so it
        # stays valid. It is only handed to the job, which calls it with the C
        # signature of src/so/abi/komira.tsv.
        var call = lib.handle[].get_symbol[NoneType]("komira_plan_stream_run")
        self.ticket = external_call["komira_mojo_sigint_take", Int64]() if latch else Int64(-1)
        # SAFETY: the job borrows the bytes' buffer, the box and the handle,
        # all of which this run owns and keeps until `close`, after `finish`
        # joined the job's thread. Moving the run moves the list, not its
        # buffer.
        self.job = external_call["komira_mojo_run_start", Int](
            call, ctx, self.bytes.unsafe_ptr(), UInt64(len(plan)), self.run, self.box
        )

    def step(mut self, lib: Library, ms: Int32 = POLL_MS) -> Bool:
        """Waits at most `ms` milliseconds for the call. True when it
        returned, or when the run was stopped now (a SIGINT came; never without
        the latch), its handle cancelled; else the run's progress is in `seen`
        and `changed`."""
        if external_call["komira_mojo_run_wait", Int32](self.job, ms) != 0:
            return True
        var now = _reading(lib, self.run)
        self.changed = not now.same(self.seen)
        self.seen = now
        if external_call["komira_mojo_sigint_since", Int32](self.ticket) != 0:
            self.stopped_by(lib, _interrupted())
            return True
        return False

    def stopped_by(mut self, lib: Library, var error: KomiraError):
        """Cancels the run, which stops at its next check, and keeps `error`
        to raise from `close`. Called at most once: `step` answers True once
        it called it, and a caller calls it only while `step` and `finish`
        kept no error."""
        _ = lib.handle[].call["komira_run_cancel", Int32](self.run)
        self.stop = error^

    def finish(mut self, lib: Library):
        """Joins the job's thread and keeps the call's status; then, when the
        run was not stopped and answered, its last reading in `seen`, with
        `changed` saying whether it differs from the one before."""
        self.status = Int(external_call["komira_mojo_run_finish", Int32](self.job))
        self.changed = False
        if not self.stop and self.status == KOMIRA_OK:
            var last = _reading(lib, self.run)
            self.changed = not last.same(self.seen)
            self.seen = last

    def close(mut self, lib: Library, ctx: Int) raises KomiraError -> Table:
        """Gives back the latch and frees the handle, then raises why the run
        was stopped, its answer released, or reads the answer; the box is
        freed on every path. A SIGINT that came while the call was returning
        stops the run too."""
        if not self.stop and external_call["komira_mojo_sigint_since", Int32](self.ticket) != 0:
            self.stop = _interrupted()
        external_call["komira_mojo_sigint_give", NoneType](self.ticket)
        lib.handle[].call["komira_run_free", NoneType](self.run)
        if self.stop:
            if self.status == KOMIRA_OK:
                # SAFETY: on KOMIRA_OK the box holds the stream the call made,
                # which nobody reads: its own release frees it.
                consumer_release_c_stream(self.box)
            self.box.unsafe_free()
            raise self.stop.take()
        return _read_stream(lib, ctx, "komira_plan_stream_run", self.status, self.box)


# SAFETY: `box` is the slot `_stream_box` allocated for this one call, owned
# by the caller until it is passed here; this function frees it exactly once,
# on every path, and the caller never touches it again.
def _read_stream(
    lib: Library, ctx: Int, op: String, rc: Int, box: Pointer[CArrowArrayStream, MutUntrackedOrigin]
) raises KomiraError -> Table:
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
        raise KomiraError(
            Stage.RUNTIME,
            String("the result could not be read: ") + String(e),
            code=String(RESULT_NOT_READ),
            status=KOMIRA_OK,
        )


def _source_call(
    lib: Library, ctx: Int, call: Int, c_path: List[UInt8], separator: UInt8, has_header: Bool, mut buf: List[UInt8], mut got: List[UInt64]
) -> Int:
    """One call of the two-call protocol of `call` (PARQUET_SOURCE,
    CSV_BINDING or JSON_BINDING) for the path `c_path`: `buf` and its length
    are the buffer and its capacity, and the call writes the length it needs
    into `got`. Returns the call's status."""
    # SAFETY: `c_path`, `buf` and `got` are lists the caller owns and keeps
    # alive across this call, borrowed for it; the library reads the path,
    # writes at most len(buf) bytes into `buf` and one UInt64 into `got`, and
    # keeps no pointer. An empty `buf` goes with a capacity of 0, so nothing is
    # written into it.
    if call == PARQUET_SOURCE:
        return Int(
            lib.handle[].call["komira_parquet_source", Int32](
                ctx, c_path.unsafe_ptr(), KOMIRA_HIVE_AUTO, buf.unsafe_ptr(), UInt64(len(buf)), got.unsafe_ptr()
            )
        )
    if call == CSV_BINDING:
        return Int(
            lib.handle[].call["komira_csv_binding", Int32](
                ctx,
                c_path.unsafe_ptr(),
                separator,
                Int32(1) if has_header else Int32(0),
                Int32(0),
                buf.unsafe_ptr(),
                UInt64(len(buf)),
                got.unsafe_ptr(),
            )
        )
    return Int(
        lib.handle[].call["komira_json_binding", Int32](
            ctx, c_path.unsafe_ptr(), buf.unsafe_ptr(), UInt64(len(buf)), got.unsafe_ptr()
        )
    )


def _source_bytes(
    lib: Library, ctx: Int, call: Int, op: String, path: String, separator: UInt8, has_header: Bool
) raises KomiraError -> List[UInt8]:
    """The bytes the call `call` (named `op`) answers for `path`, by the
    two-call protocol: the length first, then exactly that many bytes. The
    library's refusal is raised as its KomiraError; an answer whose length
    changes between the calls is RESULT_NOT_READ at stage BIND."""
    var c_path = c_string("path", path)
    var buf = List[UInt8]()
    var need = List[UInt64](length=1, fill=0)
    var rc = _source_call(lib, ctx, call, c_path, separator, has_header, buf, need)
    if rc == KOMIRA_OK:
        return List[UInt8]()
    if rc != KOMIRA_ERR_BUFFER_TOO_SMALL:
        raise refusal(lib, ctx, op, rc)
    var n = Int(need[0])
    buf = List[UInt8](length=n, fill=0)
    var got = List[UInt64](length=1, fill=0)
    rc = _source_call(lib, ctx, call, c_path, separator, has_header, buf, got)
    if rc != KOMIRA_OK:
        raise refusal(lib, ctx, op, rc)
    if Int(got[0]) != n:
        raise KomiraError(
            Stage.BIND,
            op + " changed its length between the two calls",
            code=String(RESULT_NOT_READ),
            status=rc,
        )
    return buf^


def parquet_source(lib: Library, ctx: Int, path: String) raises KomiraError -> List[UInt8]:
    """The WireParquetSource bytes of the Parquet file, glob or directory at
    `path` (komira_parquet_source with Hive partitioning detected), read as
    `_source_bytes` reads them."""
    return _source_bytes(lib, ctx, PARQUET_SOURCE, "komira_parquet_source", path, 0, False)


def csv_binding(lib: Library, ctx: Int, path: String, separator: UInt8, has_header: Bool) raises KomiraError -> List[UInt8]:
    """The WireScanBinding bytes of the CSV file at `path`, its cells between
    `separator` bytes and its first line a header when `has_header`, every
    column typed as the library infers it (komira_csv_binding, not all
    VARCHAR), read as `_source_bytes` reads them."""
    return _source_bytes(lib, ctx, CSV_BINDING, "komira_csv_binding", path, separator, has_header)


def json_binding(lib: Library, ctx: Int, path: String) raises KomiraError -> List[UInt8]:
    """The WireScanBinding bytes of the newline-delimited JSON file at `path`,
    every column typed as the library infers it (komira_json_binding), read as
    `_source_bytes` reads them."""
    return _source_bytes(lib, ctx, JSON_BINDING, "komira_json_binding", path, 0, False)


def check_files_abi(lib: Library) raises KomiraError:
    """Refuses a library older than ABI 1.15 before a `files` source is read
    through it, so that nothing is sealed or bound first: LIBRARY_VERSION_UNSUPPORTED
    naming komira_bound_source and both versions."""
    var minor = lib.version % 1000
    if minor < FILES_MINOR:
        raise KomiraError(
            Stage.SETUP,
            String("reading a files source needs komira_bound_source, which is ABI 1.") + String(FILES_MINOR)
            + "; libkomira at " + lib.path + " has ABI version " + String(lib.version // 1000) + "." + String(minor),
            code=String(LIBRARY_VERSION_UNSUPPORTED),
        )


def credential_add(lib: Library, ctx: Int, kind: Int, name: String) raises KomiraError -> Int:
    """Opens the definition of a credential of `kind` (a KOMIRA_CRED_*) named
    `name` (komira_credential_add) and answers its id."""
    var c_name = c_string("name", name)
    var out = List[Int32](length=1, fill=0)
    # SAFETY: `c_name` and `out` are lists this frame owns and keeps alive
    # across the call, borrowed for it; the library reads the name and writes
    # one Int32 into `out`, and keeps no pointer.
    var rc = Int(lib.handle[].call["komira_credential_add", Int32](ctx, Int32(kind), c_name.unsafe_ptr(), out.unsafe_ptr()))
    if rc != KOMIRA_OK:
        raise refusal(lib, ctx, "komira_credential_add", rc)
    return Int(out[0])


def credential_set(lib: Library, ctx: Int, cred_id: Int, field: Int, value: String) raises KomiraError:
    """Sets the field `field` (a KOMIRA_FIELD_*) of the open definition
    `cred_id` to the bytes of `value` (komira_credential_set). The refusal's
    text is the library's, which holds no value."""
    var bytes = List[UInt8](value.as_bytes())
    # SAFETY: `bytes` is a list this frame owns and keeps alive across the
    # call, borrowed for it; the library copies len(bytes) bytes and keeps no
    # pointer.
    var rc = Int(
        lib.handle[].call["komira_credential_set", Int32](
            ctx, Int32(cred_id), Int32(field), bytes.unsafe_ptr(), UInt64(len(bytes))
        )
    )
    if rc != KOMIRA_OK:
        raise refusal(lib, ctx, "komira_credential_set", rc)


def credential_seal(lib: Library, ctx: Int, cred_id: Int) raises KomiraError:
    """Makes the definition `cred_id` the session's value of its name
    (komira_credential_seal)."""
    var rc = Int(lib.handle[].call["komira_credential_seal", Int32](ctx, Int32(cred_id), KOMIRA_BIND_SESSION))
    if rc != KOMIRA_OK:
        raise refusal(lib, ctx, "komira_credential_seal", rc)


def bind_source(lib: Library, ctx: Int, name: String, wire: List[UInt8]) raises KomiraError:
    """Binds `name` on the session to the source of the WireBoundSource bytes
    `wire` (komira_bind_source, session scope)."""
    var c_name = c_string("name", name)
    # SAFETY: `c_name` and `wire` are lists the caller owns and keeps alive
    # across the call, borrowed for it; the library decodes the bytes and
    # keeps no pointer.
    var rc = Int(
        lib.handle[].call["komira_bind_source", Int32](
            ctx, c_name.unsafe_ptr(), wire.unsafe_ptr(), UInt64(len(wire)), KOMIRA_BIND_SESSION
        )
    )
    if rc != KOMIRA_OK:
        raise refusal(lib, ctx, "komira_bind_source", rc)


def _bound_call(lib: Library, ctx: Int, c_name: List[UInt8], mut buf: List[UInt8], mut got: List[UInt64]) -> Int:
    # SAFETY: `c_name`, `buf` and `got` are lists the caller owns and keeps
    # alive across the call, borrowed for it; the library reads the name,
    # writes at most len(buf) bytes into `buf` and one UInt64 into `got`, and
    # keeps no pointer. An empty `buf` goes with a capacity of 0.
    return Int(
        lib.handle[].call["komira_bound_source", Int32](
            ctx, c_name.unsafe_ptr(), buf.unsafe_ptr(), UInt64(len(buf)), got.unsafe_ptr()
        )
    )


def bound_source(lib: Library, ctx: Int, name: String) raises KomiraError -> List[UInt8]:
    """The WireParquetSource bytes of the table `name` bound on the session
    (komira_bound_source), by the two-call protocol of `_source_bytes`."""
    var c_name = c_string("name", name)
    var buf = List[UInt8]()
    var need = List[UInt64](length=1, fill=0)
    var rc = _bound_call(lib, ctx, c_name, buf, need)
    if rc == KOMIRA_OK:
        return List[UInt8]()
    if rc != KOMIRA_ERR_BUFFER_TOO_SMALL:
        raise refusal(lib, ctx, "komira_bound_source", rc)
    var n = Int(need[0])
    buf = List[UInt8](length=n, fill=0)
    var got = List[UInt64](length=1, fill=0)
    rc = _bound_call(lib, ctx, c_name, buf, got)
    if rc != KOMIRA_OK:
        raise refusal(lib, ctx, "komira_bound_source", rc)
    if Int(got[0]) != n:
        raise KomiraError(
            Stage.BIND,
            "komira_bound_source changed its length between the two calls",
            code=String(RESULT_NOT_READ),
            status=rc,
        )
    return buf^


def working_directory() raises KomiraError -> String:
    """The absolute path of the working directory (getcwd(3)). realpath(".")
    is not used: the farm's macOS workers refuse it."""
    var buf = List[UInt8](length=4096, fill=0)
    # SAFETY: `buf` is 4096 bytes this frame owns, borrowed for the call,
    # which writes at most that many bytes, the NUL included, and keeps no
    # pointer; it is read below, so it lives past the call.
    var p = external_call["getcwd", Int](buf.unsafe_ptr(), len(buf))
    if p == 0:
        raise KomiraError(
            Stage.SETUP,
            "the working directory could not be read, so a relative location cannot be made absolute",
            code=String(ARGUMENT_INVALID),
        )
    # getcwd succeeded, so it wrote the path and its NUL inside `buf`.
    var n = 0
    while buf[n] != 0:
        n += 1
    return String(from_utf8_lossy=Span(buf)[:n])
