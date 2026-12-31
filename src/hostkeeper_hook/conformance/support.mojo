# =============================================================================
# hostkeeper_hook/conformance/support.mojo -- what the harness is made of
# besides its checks: the paths a successful update and a rollback run, the
# reads and writes of the sandbox that turn a failure into a `Violation`, and
# the values one run leaves behind (`Run`, `Done`, `Measured`).
# =============================================================================

from std.os import stat
from std.os.path import isdir

from hostkeeper_hook.conformance.sandbox import Sandbox, Tree, snapshot
from hostkeeper_hook.conformance.types import Fault, Injection, StepRun
from hostkeeper_hook.conformance.violation import Violation
from hostkeeper_hook.line import StepReport
from hostkeeper_hook.outcome import Outcome
from hostkeeper_hook.step import Step


# --- small helpers ---------------------------------------------------------


def _success_path() -> List[Step]:
    """The steps of a successful update, in order."""
    return [Step.PREPARE, Step.CUTOVER, Step.VERIFY, Step.CLEANUP]


def _rollback_path() -> List[Step]:
    """The steps before a `rollback` of the same update."""
    return [Step.PREPARE, Step.CUTOVER]


def _slice(steps: List[Step], start: Int, end: Int) -> List[Step]:
    var out = List[Step]()
    for i in range(start, end):
        out.append(steps[i])
    return out^


def _write(path: String, text: String) raises Violation:
    """Writes `text` to `path`, whose folder must be there: `open` does not
    refuse a path under a missing folder, so it is asked first."""
    var folder = String(path[byte = 0 : path.rfind("/").or_else(-1)])
    if not isdir(folder):
        raise Violation.io_error("no folder " + folder)
    try:
        with open(path, "w") as f:
            f.write(text)
    except e:
        raise Violation.io_error(String(e))


def _size(path: String) -> Int:
    """The size of the file `path`, 0 when it cannot be read."""
    try:
        return Int(stat(path).st_size)
    except:
        return 0


def _snap(root: String) raises Violation -> Tree:
    try:
        return snapshot(root)
    except e:
        raise Violation.io_error(String(e))


def _guarded(sandbox: Sandbox) raises Violation -> Tree:
    try:
        return sandbox.guarded()
    except e:
        raise Violation.io_error(String(e))


def _world(sandbox: Sandbox) raises Violation -> Tree:
    return _snap(sandbox.world())


def _state(sandbox: Sandbox) raises Violation -> Tree:
    """The world, and the hook's record under `record/`: what a rerun must
    leave as it was and a resume must reach. The whole record is compared, so
    a record that grows on every run is a violation; a hook keeps its record
    idempotent like everything else."""
    var tree = _world(sandbox)
    var record = _snap(sandbox.record())
    for i in range(len(record.paths)):
        tree.insert(
            "record/" + record.paths[i], record.entries[i].copy(), record.modes[i]
        )
    return tree^


def _require(step: Step, wanted: Outcome, got: Outcome) raises Violation:
    """`step` ended `got`; it had to end `wanted`."""
    if not (wanted == got):
        raise Violation.unexpected_outcome(step, wanted, got)


def _scenario_name(faults: List[Injection]) -> String:
    """`cutover=Fail,rollback=Fail`; `none` for no fault."""
    if len(faults) == 0:
        return "none"
    var out = String()
    for i in range(len(faults)):
        if i > 0:
            out += ","
        out += String(faults[i].step) + "=" + String(faults[i].fault)
    return out^


def _one(step: Step, fault: Fault) -> List[Injection]:
    var out = List[Injection]()
    out.append(Injection(step, fault))
    return out^


def _two(
    first: Step, first_fault: Fault, second: Step, second_fault: Fault
) -> List[Injection]:
    var out = _one(first, first_fault)
    out.append(Injection(second, second_fault))
    return out^


# --- what one run left ------------------------------------------------------


struct Run(Copyable, Movable):
    """How a run ended, and how many kill points it reached."""

    var code: Optional[Int]
    var stdout: String
    var stderr: String
    var parked: Bool
    var gates: Int
    """Kill points reached: the size of the count file."""

    def __init__(out self, ran: StepRun, gates: Int):
        self.code = ran.code
        self.stdout = ran.stdout
        self.stderr = ran.stderr
        self.parked = ran.parked
        self.gates = gates


struct Done(Copyable, Movable):
    """One step that ended: how, and what it said."""

    var outcome: Outcome
    var report: StepReport
    var run: Run

    def __init__(out self, outcome: Outcome, var report: StepReport, var run: Run):
        self.outcome = outcome
        self.report = report^
        self.run = run^


@fieldwise_init
struct Measured(Copyable, Movable):
    """What a successful run of a step did: how many kill points it reached
    and whether it changed the world or the record."""

    var step: Step
    var gates: Int
    var changed: Bool
