# The komira engine as the runner's arm, run on plans the SQL library made
# before the run: no SQL text reaches the engine, so what is timed is the plan
# door, the optimizer, lowering and the run, not the parser or the binder.
#
# The arm is built over a directory of plans (plan_paths.mojo says its layout;
# the plan writer, `bench_plans`, makes it).
#
#   prepare  builds one context with the run's thread count and memory limit
#            (`EngineOptions.worker_count` and `memory_budget_bytes`), as
#            `KomiraArm` does, and keeps each table's real path. It reads the
#            index of the directory and refuses a table whose path is too long
#            for the placeholder every plan holds for it (a raise naming the
#            table); no table is registered, because a plan's scans carry
#            their own sources.
#   run      finds the plan by `query.key()` in the index. A key with no
#            entry, and a query whose text no longer has the digest the plan
#            was made from, are refused by a token (`REFUSAL_NO_STORED_PLAN`,
#            `REFUSAL_STORED_PLAN_STALE`); a query the SQL library refused when
#            the plans were made is answered as `KomiraArm` answers the same
#            refusal (`answer_of_refusal`). Otherwise the plan's bytes get each
#            table's real path in place of its placeholder (`bind_plan_paths`),
#            are decoded (`plan_wire.plan_from_bytes`) and run with `run_plan`
#            on the context; the batches become the answer as `KomiraArm`
#            makes it (`answer_of_outcome`). A plan whose paths cannot be bound
#            or which does not decode is an execution failure, with its message
#            on the console. The bytes of a plan, paths bound, are kept until
#            `close`, so a timed run reads no file.
#   close    drops the context. A cold rep closes and prepares again.

from std.collections import Optional
from std.pathlib import Path

from sdk_exec.engine_context import EngineContext
from sdk_exec.engine_options import EngineOptions
from sdk_exec.engine_plan import run_plan
from plan_wire import plan_from_bytes

from bench_duckdb import FaultCount
from bench_plan_index import (
    PLAN_INDEX_FILE,
    PlanIndexEntry,
    TableBinding,
    bind_plan_paths,
    padded_path,
    parse_plan_index,
    placeholder_path,
    plan_file_of,
)

from .arm import ArmAnswer, EngineArm
from .faults import process_faults
from .komira_arm import answer_of_outcome, answer_of_refusal
from .query import QuerySpec

comptime REFUSAL_NO_STORED_PLAN: String = "no_stored_plan"
"""The token of a query whose key the index of the plans does not hold."""

comptime REFUSAL_STORED_PLAN_STALE: String = "stored_plan_text_changed"
"""The token of a query whose text is not the text its stored plan was made from."""


struct StoredPlanArm(EngineArm):
    """The komira engine, driven through the plans of a directory."""

    var _plans_dir: String
    var _index: List[PlanIndexEntry]
    var _tables: List[TableBinding]
    var _bound_keys: List[String]
    var _bound: List[List[UInt8]]
    var _ctx: Optional[EngineContext]
    var last_refusal: String
    """The whole message of the most recent refusal or failure."""
    var prepares: Int
    """How many contexts `prepare` has built (a cold rep builds a new one)."""
    var closes: Int
    """How many contexts `close` has dropped."""

    def __init__(out self, var plans_dir: String):
        self._plans_dir = plans_dir^
        self._index = List[PlanIndexEntry]()
        self._tables = List[TableBinding]()
        self._bound_keys = List[String]()
        self._bound = List[List[UInt8]]()
        self._ctx = None
        self.last_refusal = String("")
        self.prepares = 0
        self.closes = 0

    def label(self) -> String:
        return String("stored_plan")

    def faults(self) -> Optional[FaultCount]:
        """The engine runs inside this process, on its own worker threads, so
        the faults of a run are the process's."""
        return process_faults()

    def is_prepared(self) -> Bool:
        return Bool(self._ctx)

    def prepare(mut self, tables: List[TableBinding], threads: Int, memory_limit_bytes: Int) raises:
        if self._ctx:
            self.close()
        var index_path = self._plans_dir + String("/") + String(PLAN_INDEX_FILE)
        var index: List[PlanIndexEntry]
        try:
            index = parse_plan_index(Path(index_path).read_text())
        except e:
            raise Error("the stored plans cannot be read from " + index_path + ": " + String(e))
        for i in range(len(tables)):
            var holder = placeholder_path(tables[i].name)
            _ = padded_path(tables[i].path, holder.byte_length(), tables[i].name)
        self._index = index^
        self._tables = tables.copy()
        self._bound_keys = List[String]()
        self._bound = List[List[UInt8]]()
        self._ctx = Optional[EngineContext](
            EngineContext(EngineOptions(worker_count=threads, memory_budget_bytes=memory_limit_bytes))
        )
        self.prepares += 1

    def _entry_of(self, key: String) -> Int:
        for i in range(len(self._index)):
            if self._index[i].key == key:
                return i
        return -1

    def _plan_bytes(mut self, entry: Int) raises -> List[UInt8]:
        """The bytes of the plan of `self._index[entry]`, its table paths bound;
        read and bound once, then kept."""
        ref e = self._index[entry]
        for i in range(len(self._bound_keys)):
            if self._bound_keys[i] == e.key:
                return self._bound[i].copy()
        var raw = Path(plan_file_of(self._plans_dir, e.key)).read_bytes()
        var bound = bind_plan_paths(raw, e.tables, self._tables)
        self._bound_keys.append(e.key.copy())
        self._bound.append(bound.copy())
        return bound^

    def run(mut self, query: QuerySpec, materialize: Bool) raises -> ArmAnswer:
        if not self._ctx:
            raise Error("the stored-plan arm is not prepared")
        var at = self._entry_of(query.key())
        if at < 0:
            self.last_refusal = String("no stored plan for ") + query.key()
            return ArmAnswer.refused(String(REFUSAL_NO_STORED_PLAN))
        if self._index[at].sha256 != query.sha256():
            self.last_refusal = (
                String("the text of ") + query.key() + String(" is not the text its stored plan was made from")
            )
            return ArmAnswer.refused(String(REFUSAL_STORED_PLAN_STALE))
        if self._index[at].refusal:
            var message = self._index[at].refusal.value()
            var colon = message.find(String(": ")).or_else(-1)
            if colon < 0:
                return answer_of_refusal(String(""), message, self.last_refusal)
            return answer_of_refusal(
                String(message[byte=0:colon]),
                String(message[byte = colon + 2 : message.byte_length()]),
                self.last_refusal,
            )
        try:
            var bytes = self._plan_bytes(at)
            var plan = plan_from_bytes(bytes^)
            var outcome = run_plan(self._ctx.value(), plan^)
            return answer_of_outcome(outcome^, materialize, self.last_refusal)
        except e:
            self.last_refusal = String("stored plan of ") + query.key() + String(": ") + String(e)
            return ArmAnswer.exec_failed(self.last_refusal.copy())

    def close(mut self) raises:
        if self._ctx:
            self._ctx = None
            self.closes += 1
        self._bound_keys = List[String]()
        self._bound = List[List[UInt8]]()
