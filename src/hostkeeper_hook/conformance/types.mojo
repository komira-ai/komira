# =============================================================================
# hostkeeper_hook/conformance/types.mojo -- what the harness is given and what
# it reports.
# =============================================================================
#
#   * `HookCommand`: the hook executable and its leading arguments.
#   * `HookRunner`: how one run of a hook step is made. The package has no
#     runner of the machine's (runner.mojo's rule: a spawn would pull the
#     supervisor's dependencies into every hook); the caller gives one, which
#     starts `program args...` with exactly `env`, in `cwd`, standard input
#     empty and a process group of its own, reads standard error line by line
#     and, at the line `PARKED`, kills the group.
#   * `FakeService`: the world a hook acts on, as a directory a test can read.
#   * `Fault`, `Injection`: a way for a fake to make a step end other than
#     well.
#   * `Trace`, `Summary`, `Scenarios`: what the harness reports.
# =============================================================================

from hostkeeper_hook.conformance.sandbox import Sandbox
from hostkeeper_hook.next import Verdict
from hostkeeper_hook.outcome import Outcome
from hostkeeper_hook.params import Params
from hostkeeper_hook.step import Step


struct StepRun(Copyable, Movable):
    """How one run of a hook step ended."""

    var code: Optional[Int]
    """The exit code; `None` for a run killed by a signal (or parked and
    killed)."""
    var stdout: String
    """What the step wrote to standard output."""
    var stderr: String
    """What it wrote to standard error, without the `PARKED` line."""
    var parked: Bool
    """The run stopped at its kill point and was killed there."""

    def __init__(
        out self,
        code: Optional[Int],
        var stdout: String,
        var stderr: String,
        parked: Bool,
    ):
        self.code = code
        self.stdout = stdout^
        self.stderr = stderr^
        self.parked = parked


trait HookRunner(Deinitable, Movable):
    """Runs one step of a hook."""

    def run(
        mut self,
        program: String,
        args: List[String],
        env: List[String],
        cwd: String,
    ) raises -> StepRun:
        """Runs `program args...` with exactly `env` (`KEY=VALUE` entries) as
        its environment, in the directory `cwd`, with standard input empty and
        a process group of its own. Reads standard error line by line and, at
        the line `PARKED`, kills the group: `parked` is then true and `code`
        `None`. Raises when the program cannot be started."""
        ...


struct HookCommand(Copyable, Movable):
    """The hook executable and its leading arguments."""

    var executable: String
    """The hook's path."""
    var hook_args: List[String]
    """Arguments before the step. The default is `["update-hook"]`, the
    convention of our own services; `[]` for an executable that takes the step
    first."""

    def __init__(out self, var executable: String):
        """A hook with the conventional `hook_args`."""
        self.executable = executable^
        self.hook_args = List[String]()
        self.hook_args.append("update-hook")

    def with_hook_args(var self, var args: List[String]) -> Self:
        """Replaces `hook_args`."""
        self.hook_args = args^
        return self^


@fieldwise_init
struct Fault(Equatable, ImplicitlyCopyable, Writable):
    """A way for a fake service to make a step end other than well."""

    var _value: Int

    comptime FAIL = Fault(0)
    """The step fails (exit 1)."""
    comptime DEFER = Fault(1)
    """The host is busy (exit 75)."""
    comptime HALT = Fault(2)
    """A check no version can repair fails (exit 76)."""

    def outcome(self) -> Outcome:
        """The outcome the step must end with."""
        if self._value == 0:
            return Outcome.FAILURE
        if self._value == 1:
            return Outcome.DEFERRED
        return Outcome.HALT

    def __eq__(self, other: Self) -> Bool:
        return self._value == other._value

    def write_to(self, mut writer: Some[Writer]):
        if self._value == 0:
            writer.write("Fail")
        elif self._value == 1:
            writer.write("Defer")
        else:
            writer.write("Halt")


@fieldwise_init
struct Injection(Copyable, Movable):
    """A fault the fake is asked to make at a step."""

    var step: Step
    var fault: Fault


trait FakeService(Deinitable, Movable):
    """The world a hook acts on, as a directory a test can read, and the
    knobs the harness turns.

    The harness makes a new `Sandbox` for every scenario and asks the fake to
    `init` it. Everything the hook changes in the service must land in
    `sandbox.world()`, so that the harness can compare worlds; the fake's
    changes should pass a kill point each, so that the harness can stop the
    hook before them."""

    def init(mut self, sandbox: Sandbox) raises:
        """Stages the release in `sandbox.artifact()` and sets the world to
        its starting state."""
        ...

    def env(self, sandbox: Sandbox) -> List[String]:
        """The environment of the hook process, as `KEY=VALUE` entries: how it
        finds the sandbox's directories. Nothing else of the harness's
        environment is inherited."""
        ...

    def params(self) -> Params:
        """The hook's `[params]` table (the harness adds the reserved
        keys)."""
        ...

    def inject(
        mut self, sandbox: Sandbox, step: Step, fault: Fault
    ) raises -> Bool:
        """Arranges for `step` to end as `fault`, from now on. `False` if this
        fake cannot make that happen at that step (not every service has a
        `halt`); the scenario is then skipped and said to be."""
        ...

    def residue(self, sandbox: Sandbox) raises -> List[String]:
        """What only the update needed and is still there (a cordon, a staged
        copy): empty after a `cleanup` that succeeded and after a `rollback`
        that was reversible."""
        ...

    def start_work(mut self, sandbox: Sandbox) raises -> Bool:
        """Puts work in flight in `sandbox.world()` that does not end by
        itself (a lease, a job), for the `drain` past its deadline of check 9:
        what this call changes in the world is the work, which the `drain`
        must leave as it was. `False` if this fake has no work to put in
        flight; the scenario is then skipped and said to be."""
        ...


struct Trace(Copyable, Movable):
    """The steps the updater ran for one scenario and what it reported."""

    var steps: List[Step]
    """The steps run, in order."""
    var outcomes: List[Outcome]
    """How each step ended (same length as `steps`)."""
    var verdict: Verdict
    """What the updater reported at the end."""

    def __init__(
        out self,
        var steps: List[Step],
        var outcomes: List[Outcome],
        var verdict: Verdict,
    ):
        self.steps = steps^
        self.outcomes = outcomes^
        self.verdict = verdict^


struct Scenarios(Copyable, Movable):
    """The scenarios of a check: those run and those the fake cannot make."""

    var ran: List[String]
    """The scenarios run, as `step=fault` lists."""
    var skipped: List[String]
    """The scenarios the fake service said it cannot produce."""

    def __init__(out self):
        self.ran = List[String]()
        self.skipped = List[String]()


struct Summary(Copyable, Movable):
    """What `check` ran."""

    var kill_points: Int
    """Kill points over a whole successful update: how many times a hook was
    stopped."""
    var scenarios: List[String]
    """The scenarios run, as `step=fault` lists."""
    var skipped: List[String]
    """The scenarios the fake service said it cannot produce."""

    def __init__(
        out self,
        kill_points: Int,
        var scenarios: List[String],
        var skipped: List[String],
    ):
        self.kill_points = kill_points
        self.scenarios = scenarios^
        self.skipped = skipped^
