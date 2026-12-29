# =============================================================================
# hostkeeper_hook/conformance/_example.mojo -- the example update hook the
# harness is proven against, run in this process.
# =============================================================================
#
# Port of `tests/bin/example_hook.rs` and `tests/support/mod.rs` of the Rust
# crate `hostkeeper-hook`. Everything here is private to the package: it is
# the test fixture of the conformance tests, not API.
#
# The service is a blue/green pair in a directory (`EXAMPLE_WORLD`): a link
# `current` to the live version, and while an update runs a staged `next` and
# a `cordon`. `cleanup` is the commit: it retires the old version (`retired`)
# and says `reversible: false`. With `--irreversible-cutover` the commit is
# `cutover` instead: it stops the old version (`stopped`) before it moves the
# link, and a rollback can repair the link but not give back what was lost.
#
# The hook's record is a file per key in `EXAMPLE_RECORD`. Every change to the
# world or the record passes a kill point first. Faults come from
# `EXAMPLE_FAULTS/<step>` (`fail`, `defer`, `halt`) and take effect when a
# step has done its work. `EXAMPLE_OUTSIDE` is the service's own data
# directory, which the hook must never write. (The environment is the
# harness's contract with the example and is read from the list the harness
# passes, never from the process.)
#
# A `--defect=<name>` is one flaw the harness must refuse (see the tests); a
# `--behaviour=<name>` (repeatable) is a behaviour a hook may show for safety
# and that the harness accepts only when the test declares it
# (`Allowances`), with the variants that stay refused even then:
#
#   * `forgets-commit`: `rollback` also removes the `stop_begun` tombstone, so
#     a rerun that finds no record says `reversible: true` where the first
#     said `false`. With it, `rollback-rerun-fails`: such a rerun fails
#     instead; `rollback-rerun-touches-world` and
#     `rollback-rerun-touches-record`: such a rerun also writes `rerun` in the
#     world or the record.
#   * `cordon-unowned`: `prepare` records the cordon as its own
#     (`cordon_mine`) right after placing it, and a run that finds a cordon it
#     has not recorded takes it for an operator's: it neither rewrites nor
#     lifts it. `cordon-recorded-late`: it records the cordon two changes
#     later. `cordon-unowned-noted`: as `cordon-unowned`, and it also notes the
#     foreign cordon in the world. `cordon-recorded-first`: it records the
#     cordon before placing it, but a run that finds a cordon and no
#     `prepared` takes it for an operator's anyway and drops its record.
#     `cordon-sandboxed`, with one of these: the cordon holds its sandbox's
#     directory name and the world's path, which differ from sandbox to
#     sandbox.
#   * `first-install-no-rollback`: with no previous release in the params,
#     `rollback` after `cutover` fails with `no_previous_release`, says
#     `reversible: false` and changes nothing. `no-rollback-after-cutover`: it
#     does so with a previous release too. Variants of the first (every run):
#     `first-install-no-rollback-busy` says `agent_busy`;
#     `first-install-defers-rollback` and `first-install-halts-rollback` exit
#     75 and 76 instead; `first-install-no-rollback-undoes` and
#     `first-install-no-rollback-undoes-record` take `next` from the world or
#     `target` from the record first. Variants of every run after the first in
#     one harness: `first-install-no-rollback-then-busy` says `agent_busy`;
#     `first-install-no-rollback-once` rolls back;
#     `first-install-no-rollback-rerun-undoes` and
#     `first-install-no-rollback-rerun-undoes-record` take `next` or `target`
#     first; `first-install-no-rollback-rerun-flips` says `reversible: true`.
#
# Not here, because they need a second process: the `descendant` behaviour,
# and a `drain` with no deadline while work is left, which waits for the work
# to end; in process the example raises an error that says it cannot wait.
#
# `drain` takes the service out of service (`drained` in the world, and in the
# record the run that drained it) and returns once `work/` in the world is
# empty; with work left once the params' drain deadline has passed, it resumes
# the service, cuts no work, and exits 75. `resume` puts the service back if
# the record says it was drained, and does nothing if not. Their defects:
# `drain-not-idempotent` and `resume-not-idempotent` (a second run writes
# again), `drain-ignores-deadline` (exits 0 with work left past the
# deadline), `drain-cuts-work` (empties `work/` at the deadline),
# `deadline-stays-drained` (exits 75 without resuming), `deadline-defers-idle`
# (exits 75 past the deadline with no work left),
# `resume-without-drain-writes` (writes `resumed` whether drained or not) and
# `resume-leaves-drained` (keeps `drained` in the world).
#
# How a kill point works in process: the hook counts a point by one byte in
# `<UPDATE_HOOK_GATE_DIR>/gate-count` and, at the `UPDATE_HOOK_KILL_AT`-th
# byte, stops with a `_Stop` that says it is parked; `_example_main` turns it
# into a run killed there (`parked`, no exit code). An exit code is returned,
# not exited; the `signal` defect is a run with no exit code that is not
# parked.
# =============================================================================

from std.os import makedirs
from std.os.path import exists

from hostkeeper_hook._ffi import _os_error, _symlink
from hostkeeper_hook.conformance._example_hook import _Hook
from hostkeeper_hook.conformance._example_io import _End, _Gate, _read_text
from hostkeeper_hook.conformance.sandbox import (
    GATE_DIR_VAR,
    KILL_AT_VAR,
    Sandbox,
)
from hostkeeper_hook.conformance.types import (
    FakeService,
    Fault,
    HookCommand,
    HookRunner,
    StepRun,
)
from hostkeeper_hook.line import StepReport
from hostkeeper_hook.outcome import Outcome
from hostkeeper_hook.params import Params, Scalar
from hostkeeper_hook.step import Step

comptime _EXAMPLE_PROGRAM = "hostkeeper-hook-example"
"""The `executable` of a `HookCommand` that `_ExampleRunner` runs."""

comptime _LEASE = "lease-1"
"""The name of the lease of `_ExampleFake.start_work` in `work/`."""


# --- the command line and the run ------------------------------------------


def _env_get(env: List[String], name: String) -> Optional[String]:
    """The value of `name` in `KEY=VALUE` entries."""
    var prefix = name + "="
    for i in range(len(env)):
        if env[i].startswith(prefix):
            return Optional[String](String(env[i][byte = prefix.byte_length() :]))
    return None


def _step_named(word: String) -> Optional[Step]:
    var steps: List[Step] = [
        Step.PREPARE,
        Step.CUTOVER,
        Step.VERIFY,
        Step.ROLLBACK,
        Step.CLEANUP,
        Step.UNINSTALL,
        Step.DRAIN,
        Step.RESUME,
    ]
    for i in range(len(steps)):
        if steps[i].name() == word:
            return Optional[Step](steps[i])
    return None


struct _Attempt(Movable):
    """What `_attempt` made of one run."""

    var end: Optional[_End]
    var parked: Bool
    var signalled: Bool
    var message: String

    def __init__(
        out self,
        var end: Optional[_End],
        parked: Bool,
        signalled: Bool,
        var message: String,
    ):
        self.end = end^
        self.parked = parked
        self.signalled = signalled
        self.message = message^


def _attempt(
    mut hook: _Hook, step: Step, artifact: Optional[String], params_file: String
) -> _Attempt:
    """Runs the step and lets go of the record lock, whichever way it ends."""
    try:
        var end = hook.run(step, artifact, params_file)
        hook.release()
        return _Attempt(Optional[_End](end^), False, False, String())
    except stop:
        hook.release()
        return _Attempt(None, stop.parked, stop.signalled, stop.message)


def _example_main(args: List[String], env: List[String], cwd: String) -> StepRun:
    """Runs the example as the program `<args>` with the environment `env`:
    `[update-hook] [--irreversible-cutover] [--defect=<name>]
    [--behaviour=<name>]... <step> [artifact] --params <file>`, or the step
    first when the first argument is not `update-hook`. Returns how the run
    ended, instead of exiting."""
    var rest = args.copy()
    if len(rest) > 0 and rest[0] == "update-hook":
        _ = rest.pop(0)
    var hook = _Hook()
    hook.world = _env_get(env, "EXAMPLE_WORLD").or_else(String())
    hook.record = _env_get(env, "EXAMPLE_RECORD").or_else(String())
    hook.outside = _env_get(env, "EXAMPLE_OUTSIDE").or_else(String())
    hook.faults = _env_get(env, "EXAMPLE_FAULTS").or_else(String())
    hook.gate = _Gate.parse(
        _env_get(env, String(GATE_DIR_VAR)), _env_get(env, String(KILL_AT_VAR))
    )
    while len(rest) > 0:
        var flag = rest[0]
        if flag == "--irreversible-cutover":
            hook.irreversible = True
        elif flag.startswith("--defect="):
            hook.defect = String(flag[byte=9:])
        elif flag.startswith("--behaviour="):
            hook.behaviours.append(String(flag[byte=12:]))
        else:
            break
        _ = rest.pop(0)
    hook.late = hook.is_defect("flaky-gates") and hook.runs() > 4
    # The invocation: the step, an optional artifact, `--params <file>`.
    if len(rest) == 0:
        return StepRun(2, String(), "hostkeeper-hook-example: no step\n", False)
    var named = _step_named(rest[0])
    if not named:
        return StepRun(
            2,
            String(),
            "hostkeeper-hook-example: unknown step " + rest[0] + "\n",
            False,
        )
    var step = named.value()
    var artifact: Optional[String] = None
    var params_file = String()
    var i = 1
    while i < len(rest):
        if rest[i] == "--params":
            if i + 1 >= len(rest):
                return StepRun(
                    2, String(), "hostkeeper-hook-example: --params needs a file\n", False
                )
            params_file = rest[i + 1]
            i += 2
        else:
            artifact = Optional[String](rest[i])
            i += 1
    hook.ungated = hook.is_defect("ungated") or (
        hook.is_defect("ungated-cutover") and step == Step.CUTOVER
    )
    var made = _attempt(hook, step, artifact, params_file)
    if made.parked:
        return StepRun(None, String(), String(), True)
    if made.signalled:
        return StepRun(None, String(), String(), False)
    var stderr = String()
    var outcome = Outcome.FAILURE
    var report = StepReport()
    if made.end:
        outcome = made.end.value().outcome
        report = made.end.value().report.copy()
    else:
        stderr = (
            "hostkeeper-hook-example: " + String(step.name()) + ": " + made.message + "\n"
        )
        report.detail = Optional[String](made.message)
    # The defects that break how a step ends rather than what it does.
    if step == Step.VERIFY:
        if hook.is_defect("no-line-on-success"):
            return StepRun(0, String(), stderr, False)
        if hook.is_defect("exit-2"):
            return StepRun(
                2, String(), stderr + "hostkeeper-hook-example: giving up with 2\n", False
            )
        if hook.is_defect("bad-line"):
            return StepRun(outcome.code(), String('{"class":\n'), stderr, False)
        if hook.is_defect("array-line"):
            return StepRun(
                outcome.code(), String("[null,null,null,null,null,null]\n"), stderr, False
            )
    return StepRun(outcome.code(), report.to_line() + "\n", stderr, False)


struct _ExampleRunner(HookRunner, Movable):
    """`HookRunner` that runs the example in this process instead of
    spawning it: the program must be `_EXAMPLE_PROGRAM`."""

    def __init__(out self):
        pass

    def run(
        mut self,
        program: String,
        args: List[String],
        env: List[String],
        cwd: String,
    ) raises -> StepRun:
        if program != _EXAMPLE_PROGRAM:
            raise Error(program + ": No such file or directory (os error 2)")
        return _example_main(args, env, cwd)


# --- the fake service of the example ---------------------------------------


struct _ExampleFake(FakeService, Movable):
    """The fake service of the example hook: a blue/green pair in `world/`,
    version `v1` live and `v2` staged in the artifact."""

    var no_halt: Bool
    """The fake cannot make a step halt (a service with no check that cannot
    be repaired)."""
    var operator_cordon: Optional[String]
    """An operator has cordoned the host before the update, with this lease
    state: it is in the world from the start and is no residue of the
    update."""

    def __init__(out self):
        self.no_halt = False
        self.operator_cordon = None

    def without_halt(var self) -> Self:
        self.no_halt = True
        return self^

    def with_operator_cordon(var self, var lease: String) -> Self:
        self.operator_cordon = Optional[String](lease^)
        return self^

    def init(mut self, sandbox: Sandbox) raises:
        with open(sandbox.artifact() + "/VERSION", "w") as f:
            f.write("v2\n")
        var made = _symlink("v1", sandbox.world() + "/current")
        if made < 0:
            raise Error(String(_os_error(Int(made))))
        if self.operator_cordon:
            with open(sandbox.world() + "/cordon", "w") as f:
                f.write(self.operator_cordon.value())
        makedirs(sandbox.root() + "/faults", exist_ok=True)

    def env(self, sandbox: Sandbox) -> List[String]:
        var out = List[String]()
        out.append("EXAMPLE_WORLD=" + sandbox.world())
        out.append("EXAMPLE_RECORD=" + sandbox.record())
        out.append("EXAMPLE_OUTSIDE=" + sandbox.outside())
        out.append("EXAMPLE_FAULTS=" + sandbox.root() + "/faults")
        return out^

    def params(self) -> Params:
        var params = Params()
        params.insert("promotion_bound_secs", Scalar.integer(Int64(900)))
        return params^

    def inject(
        mut self, sandbox: Sandbox, step: Step, fault: Fault
    ) raises -> Bool:
        if fault == Fault.HALT and self.no_halt:
            return False
        var word = String("fail")
        if fault == Fault.DEFER:
            word = "defer"
        elif fault == Fault.HALT:
            word = "halt"
        with open(sandbox.root() + "/faults/" + String(step.name()), "w") as f:
            f.write(word)
        return True

    def residue(self, sandbox: Sandbox) raises -> List[String]:
        var left = List[String]()
        var names: List[String] = ["next", "cordon"]
        for i in range(len(names)):
            var path = sandbox.world() + "/" + names[i]
            if not exists(path):
                continue
            if names[i] == "cordon" and self.operator_cordon:
                var held = _read_text(path)
                if held and held.value() == self.operator_cordon.value():
                    continue
            left.append(names[i])
        return left^

    def start_work(mut self, sandbox: Sandbox) raises -> Bool:
        """One lease in `work/`, which only a test removes: work that does not
        end by itself."""
        makedirs(sandbox.world() + "/work", exist_ok=True)
        with open(sandbox.world() + "/work/" + String(_LEASE), "w") as f:
            f.write("job 1")
        return True


# --- hook commands the tests use --------------------------------------------


def _example(args: List[String]) -> HookCommand:
    """The example hook, with these arguments before the step."""
    return HookCommand(String(_EXAMPLE_PROGRAM)).with_hook_args(args.copy())


def _example_with(defect: String) -> HookCommand:
    """The example hook with the conventional `hook_args` and one defect."""
    var args = List[String]()
    args.append("update-hook")
    args.append("--defect=" + defect)
    return _example(args)


def _behaving(irreversible: Bool, behaviours: List[String]) -> HookCommand:
    """The example hook with these behaviours, and its commit at `cutover`
    when `irreversible`."""
    var args = List[String]()
    args.append("update-hook")
    if irreversible:
        args.append("--irreversible-cutover")
    for i in range(len(behaviours)):
        args.append("--behaviour=" + behaviours[i])
    return _example(args)
