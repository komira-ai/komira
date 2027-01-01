# =============================================================================
# komira_so_door/so_door.mojo -- a session on libkomira, for tests.
# =============================================================================
#
# Everything here takes and returns values. The C calls, and who owns each
# foreign pointer, are komira_plan_harness/door_ffi.mojo.
#
# Opening checks, in this order, each a named error:
#   SO_DOOR_NOT_LOADED     the loader cannot open the library
#   SO_DOOR_MISSING_CALL   it lacks komira_abi_version, so it is not libkomira
#   SO_DOOR_ABI_MISMATCH   its ABI version is not the one the test expects
#   SO_DOOR_MISSING_CALL   it lacks another call this client makes
#   SO_DOOR_NO_CONTEXT     the engine did not start
#
# A plan libkomira refuses is SO_DOOR_REFUSED, with the refusal's status, step,
# code and message; `refusal` gives them as fields. A library that breaks the
# contract of a call is one of door_ffi.mojo's PLAN_DOOR_ errors. A plan can run
# under a run handle (`new_run`), which cancels it and counts its segments; a
# library without those calls is SO_DOOR_MISSING_CALL there, not at the opening.
#
# The calls that describe the file at a path (`arrow_binding`, `orc_binding`,
# `parquet_schema`, `parquet_source`) are looked up when they are made, not at
# the opening: a library without one is SO_DOOR_MISSING_CALL there. A path
# libkomira refuses is SO_DOOR_REFUSED; `*_refusal` give the refusal's fields,
# and are SO_DOOR_ANSWERED when the path is described.
# =============================================================================

from std.sys import CompilationTarget

from arrow.table import Table
from komira_plan_harness.door_ffi import (
    DOOR_OK,
    DoorLibrary,
    DoorRun,
    DoorSession,
    PathAnswer,
    PlanAnswer,
    run_calls,
)

# src/so/tests/gate/gate_version.mojo holds libkomira to the same number.
comptime KOMIRA_ABI = 2000
"""The ABI version (major * 1000 + minor) of the libkomira this tree builds:
the `version` line of src/so/abi/komira.tsv. The version is held exactly, so a
change that raises it raises this too, and the tests of this package fail
until it does."""

comptime SONAME: StaticString = "libkomira.dylib" if CompilationTarget.is_macos() else "libkomira.so"
"""The library's file name, opened from the loader's search path (`lib_dirs`)."""


comptime STATUS_CANCELLED = -6
"""KOMIRA_ERR_CANCELLED: the status of a plan a cancelled run stopped."""

# The steps of `SoRefusal.step`, KOMIRA_STEP_* of src/so/abi/komira.tsv.
comptime REFUSED_AT_DECODE = 0
"""KOMIRA_STEP_NONE, which libkomira gives a plan it cannot decode."""
comptime REFUSED_AT_BIND = 2
comptime REFUSED_AT_LOWER = 4
comptime REFUSED_AT_EXECUTE = 5


struct SoRefusal(Copyable, Movable, Writable):
    """Why libkomira refused a plan: the call's status (`KOMIRA_ERR_*`), the
    step it stopped at (`KOMIRA_STEP_*`), the error's code ("" when it has
    none) and its message."""

    var status: Int
    var step: Int
    var code: String
    var message: String

    def __init__(out self, status: Int, step: Int, var code: String, var message: String):
        self.status = status
        self.step = step
        self.code = code^
        self.message = message^

    def write_to[W: Writer](self, mut writer: W):
        writer.write("status ", self.status, ", step ", self.step, ", code `", self.code, "`: ", self.message)


def _calls() -> List[String]:
    """Every call this client makes, in the order it makes them first."""
    return [
        "komira_abi_version",
        "komira_ctx_new_with_options",
        "komira_ctx_free",
        "komira_plan_stream",
        "komira_last_error_step",
        "komira_last_error_code",
        "komira_last_error",
    ]


struct SoDoor(Movable):
    """One session on libkomira. Not Copyable: it owns the context, which is
    freed with it."""

    var _s: DoorSession
    var path: String
    var abi_version: Int

    def __init__(out self, var session: DoorSession, var path: String, abi_version: Int):
        self._s = session^
        self.path = path^
        self.abi_version = abi_version

    @staticmethod
    def open(
        *, expected_abi: Int = KOMIRA_ABI, workers: Int = 0, memory_budget_bytes: Int = 0
    ) raises -> SoDoor:
        """A session on the libkomira the build made, found by its file name.
        `workers` and `memory_budget_bytes` are komira_ctx_new_with_options'
        (0 for either is the host's own value)."""
        return SoDoor.open_at(
            String(SONAME), expected_abi=expected_abi, workers=workers, memory_budget_bytes=memory_budget_bytes
        )

    @staticmethod
    def open_at(
        path: String, *, expected_abi: Int, workers: Int = 0, memory_budget_bytes: Int = 0
    ) raises -> SoDoor:
        """`open` for the library file at `path`: a stand-in that a test holds
        this client, or a comparison, to."""
        var lib: DoorLibrary
        try:
            lib = DoorLibrary(path)
        except e:
            raise Error(String("SO_DOOR_NOT_LOADED: ") + path + ": " + String(e))
        var names = _calls()
        if not lib.has_symbol(names[0]):
            raise Error(String("SO_DOOR_MISSING_CALL: ") + path + " has no " + names[0])
        var version = Int(lib.abi_version())
        if version != expected_abi:
            raise Error(
                String("SO_DOOR_ABI_MISMATCH: ") + path + " reports ABI version " + String(version)
                + ", this test expects " + String(expected_abi)
            )
        var missing = lib.first_missing(names)
        if missing:
            raise Error(String("SO_DOOR_MISSING_CALL: ") + path + " has no " + missing.value())
        var session: DoorSession
        try:
            session = DoorSession(lib, workers, memory_budget_bytes)
        except e:
            raise Error(String("SO_DOOR_NO_CONTEXT: ") + path + ": " + String(e))
        return SoDoor(session^, path.copy(), version)

    def _last_refusal(self, status: Int32) raises -> SoRefusal:
        """The last error of the context, read before any other call on it."""
        return SoRefusal(
            Int(status),
            Int(self._s.last_error_step()),
            self._s.copied_text["komira_last_error_code"](),
            self._s.copied_text["komira_last_error"](),
        )

    def new_run(self) raises -> DoorRun:
        """A run handle: it cancels the plans run under it and counts their
        segments. SO_DOOR_MISSING_CALL when the library has no such calls."""
        for name in run_calls():
            if not self._s.has_symbol(name):
                raise Error(String("SO_DOOR_MISSING_CALL: ") + self.path + " has no " + name)
        return DoorRun(self._s)

    def run(mut self, plan: List[UInt8]) raises -> Table:
        """The rows of `plan` (`WirePlanEnvelope` bytes), every buffer copied:
        they outlive the session. Raises SO_DOOR_REFUSED when libkomira refuses
        the plan."""
        return self._rows(self._s.plan_stream(plan))

    def run(mut self, plan: List[UInt8], under: DoorRun) raises -> Table:
        """`run` under a run handle of this library."""
        return self._rows(self._s.plan_stream_run(plan, under))

    def _described[symbol: StaticString](mut self, path: String, mode: Optional[Int32] = None) raises -> PathAnswer:
        if not self._s.has_symbol(String(symbol)):
            raise Error(String("SO_DOOR_MISSING_CALL: ") + self.path + " has no " + String(symbol))
        return self._s.path_bytes[symbol](path, mode)

    def _bytes[symbol: StaticString](mut self, path: String, mode: Optional[Int32] = None) raises -> List[UInt8]:
        var answer = self._described[symbol](path, mode)
        if answer.status != DOOR_OK:
            raise Error(String("SO_DOOR_REFUSED: ") + String(self._last_refusal(answer.status)))
        return answer.bytes.copy()

    def _path_refusal[symbol: StaticString](
        mut self, path: String, mode: Optional[Int32] = None
    ) raises -> SoRefusal:
        var answer = self._described[symbol](path, mode)
        if answer.status == DOOR_OK:
            raise Error(
                String("SO_DOOR_ANSWERED: ") + String(symbol) + " was expected to refuse '" + path
                + "' and answered " + String(len(answer.bytes)) + " byte(s)"
            )
        return self._last_refusal(answer.status)

    def arrow_binding(mut self, path: String) raises -> List[UInt8]:
        """The `WireScanBinding` bytes of the Arrow IPC file at `path`."""
        return self._bytes["komira_arrow_binding"](path)

    def arrow_binding_refusal(mut self, path: String) raises -> SoRefusal:
        """Why libkomira refuses `path` as an Arrow IPC file."""
        return self._path_refusal["komira_arrow_binding"](path)

    def orc_binding(mut self, path: String) raises -> List[UInt8]:
        """The `WireScanBinding` bytes of the ORC file at `path`."""
        return self._bytes["komira_orc_binding"](path)

    def orc_binding_refusal(mut self, path: String) raises -> SoRefusal:
        """Why libkomira refuses `path` as an ORC file."""
        return self._path_refusal["komira_orc_binding"](path)

    def parquet_schema(mut self, path: String) raises -> List[UInt8]:
        """The `WireSchema` bytes of the Parquet file at `path`."""
        return self._bytes["komira_parquet_schema"](path)

    def parquet_source(mut self, path: String, hive_partitioning: Int32) raises -> List[UInt8]:
        """The `WireParquetSource` bytes of the Parquet files `path` names,
        under the `KOMIRA_HIVE_*` mode given."""
        return self._bytes["komira_parquet_source"](path, hive_partitioning)

    def parquet_source_refusal(mut self, path: String, hive_partitioning: Int32) raises -> SoRefusal:
        """Why libkomira refuses `path` as Parquet files under that mode."""
        return self._path_refusal["komira_parquet_source"](path, hive_partitioning)

    def refusal(mut self, plan: List[UInt8]) raises -> SoRefusal:
        """The refusal of a plan the test expects libkomira to refuse. Raises
        SO_DOOR_ANSWERED when the plan answers."""
        return self._refused(self._s.plan_stream(plan))

    def refusal(mut self, plan: List[UInt8], under: DoorRun) raises -> SoRefusal:
        """`refusal` under a run handle of this library."""
        return self._refused(self._s.plan_stream_run(plan, under))

    def _rows(self, var answer: PlanAnswer) raises -> Table:
        if answer.status != DOOR_OK:
            raise Error(String("SO_DOOR_REFUSED: ") + String(self._last_refusal(answer.status)))
        return answer.table.take()

    def _refused(self, var answer: PlanAnswer) raises -> SoRefusal:
        if answer.status == DOOR_OK:
            raise Error(
                String("SO_DOOR_ANSWERED: the plan was expected to be refused and answered ")
                + String(answer.table.value().num_rows()) + " row(s)"
            )
        return self._last_refusal(answer.status)
