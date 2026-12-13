# hostkeeper_hook

hostkeeper's update-hook contract, both sides. The hook's side does not depend
on the service a hook updates and is ported from the Rust crate
`js-update-hook` of komira-ai/jobscheduler: the step names, how a step ends
(its exit status and the JSON last line of its output), the locked state
folder and its record, the unit managers over `systemctl` and `launchctl`,
the release link swap and the kill-point gate. The updater's side and the
conformance harness are ported from the Rust crate `hostkeeper-hook` of
komira-ai/hostkeeper: the updater's lenient reading of the last line, what it
runs after each step (`next`), the params file it writes, the readers of
`systemctl show` and `launchctl print`, and the harness a service's tests run
its hook through (`hostkeeper_hook.conformance`).

| item | what it is |
|---|---|
| `Step`, `MaintenanceStep`, `UnknownStep` | the step words a hook is run with, and the refusal of any other word |
| `Outcome` | how a step ends: exit 0 (`SUCCESS`), 1 (`FAILURE`), 75 (`DEFERRED`), 76 (`HALT`) |
| `Report`, `Class`, `ReasonToken`, `is_reason_token`, `MAX_REASON_LEN` | the JSON line a step prints last, with the hook's own reason words |
| `Held`, `peek`, `Document`, `StateError`, `StateErrorKind`, `DirStat`, `DirProblem`, `DirProblemKind`, `check_dir`, `check_ancestor`, `fd_stat`, `FdStat`, `StatFn`, `RECORD_FILE`, `TEMP_FILE`, `LOCK_FILE`, `RECORD_MAX` | the state folder: checked, locked, its record loaded and saved whole |
| `Units`, `SystemUnits`, `LaunchUnits`, `UnitState`, `PortError`, `PortErrorKind`, `SYSTEMCTL`, `LAUNCHCTL`, `SETTLE_READS` | stop, start and read a unit through `systemctl` or `launchctl` |
| `CommandRunner`, `RunFailed`, `Streams`, `reads_no_standard_error` | how a program is run; the hook gives the runner |
| `swap_link`, `read_link`, `real_path`, `resolved`, `leads_to`, `points_at`, `same_dir`, `Link`, `SystemLink`, `OsError` | the release link and where it leads |
| `Clock`, `SystemClock`, `Gate`, `NoGate` | the time a wait reads, and the points a test stops a step at |
| `is_plain`, the `*_SECS` bounds | a path spelt as its canonical form; the bounds of a step's waits |
| `StepReport`, `LenientRead`, `LineError`, `LineErrorKind`, `REASON_LEASES_LIVE`, `REASON_PACKAGE_MANAGER_BUSY` | the updater's reading of the last line: strict (`parse_line`, `from_stdout`) and lenient (`read`, `read_with_warnings`); `reversible` printed only when stated or false |
| `next`, `Next`, `NextKind`, `Context`, `Verdict`, `VerdictKind`, `Phase` | what the updater runs after a step ended, as a pure function of the step, its outcome, its report and a small context |
| `Params`, `Scalar`, `ScalarKind`, `ParamsError`, `ParamsErrorKind`, the `*_KEY` names | the `--params` file the updater writes (`to_toml`), and its check before writing (`validate`) |
| `read_systemctl_show`, `ShownUnit`, `ShownActive`, `ShownRestarts`, `SYSTEMCTL_SHOW_PROPERTIES`, `read_launchctl_print`, `PrintedJob`, `JobState`, `JobStateKind`, `UnitTextError`, `UnitTextErrorKind` | the text `systemctl show` and `launchctl print` print, read into what a unit is doing |
| `hostkeeper_hook.conformance`: `Conformance`, `check`, `FakeService`, `HookRunner`, `HookCommand`, `Fault`, `Violation`, `Allowances`, `Sandbox`, `snapshot`, `changes` | the harness: runs a hook through every check of the contract against a fake service, through a runner the caller gives |

## Examples

Point a release link at a new release, atomically:

<!-- mojo-hidden from std.testing import assert_equal, assert_true -->
```mojo
from std.os import listdir, remove, rmdir
from std.tempfile import mkdtemp
from hostkeeper_hook import read_link, swap_link

var dir = mkdtemp()
var link = dir + "/current"
swap_link(link, "releases/1.0")
swap_link(link, "releases/1.1")
assert_equal(read_link(link).value(), "releases/1.1")
assert_equal(len(listdir(dir)), 1)
remove(link)
rmdir(dir)
```

End a step: the outcome is the exit status, the report the last line.

<!-- mojo-hidden from std.testing import assert_equal, assert_true -->
```mojo module
from hostkeeper_hook import (
    CUTOVER_MARGIN_SECS,
    MAX_REASON_LEN,
    POLL_SECS,
    PREPARE_MARGIN_SECS,
    ROLLBACK_MARGIN_SECS,
    START_WAIT_SECS,
    VERIFY_MARGIN_SECS,
    Class,
    Outcome,
    ReasonToken,
    Report,
    Step,
    UnknownStep,
    is_reason_token,
)


@fieldwise_init
struct Why(ReasonToken):
    var _value: Int

    def as_str(self) -> StaticString:
        return "unit_broken"


def refusal(word: String) -> String:
    try:
        _ = Step.parse(word)
    except e:
        return String(e)
    return String()


def main() raises:
    assert_equal(String(Step.parse("cutover")), "cutover")
    # Any other word is refused, quoted as Rust's {:?} quotes it.
    assert_equal(refusal("Cutover"), 'unknown step "Cutover"')
    assert_equal(String(UnknownStep("a\tb")), 'unknown step "a\\tb"')
    assert_equal(Outcome.DEFERRED.code(), 75)
    assert_equal(
        Report[Why]().to_line(),
        '{"class":"release","promotion_pending":false,"reversible":true}',
    )
    var report = Report[Why].failure(Why(0), "unit did not start")
    report.class_ = Class.ENVIRONMENT
    report.retry_after_secs = UInt64(300)
    assert_equal(
        report.to_line(),
        '{"class":"environment","detail":"unit did not start",'
        + '"promotion_pending":false,"reason":"unit_broken",'
        + '"retry_after_secs":300,"reversible":true}',
    )
    assert_equal(is_reason_token("Unit-Broken"), False)
    assert_true(is_reason_token("u" * MAX_REASON_LEN))
    assert_equal(is_reason_token("u" * (MAX_REASON_LEN + 1)), False)
    # The bounds a step's waits are built from, in seconds.
    assert_equal(POLL_SECS, UInt64(10))
    assert_equal(START_WAIT_SECS, UInt64(120))
    assert_equal(PREPARE_MARGIN_SECS, UInt64(60))
    assert_equal(CUTOVER_MARGIN_SECS, UInt64(60))
    assert_equal(VERIFY_MARGIN_SECS, UInt64(15))
    assert_equal(ROLLBACK_MARGIN_SECS, UInt64(60))
```

Hold the state folder and keep a record in it. The `StatFn` here says every
folder is root's and private; a hook uses `FdStat`, which reads the folder
(`fd_stat` of the descriptor the walk opened).

<!-- mojo-hidden from std.testing import assert_equal, assert_false, assert_true -->
```mojo module
from std.os import remove, rmdir
from std.os.path import exists
from std.tempfile import mkdtemp
from json import JsonValue
from hostkeeper_hook import (
    LOCK_FILE,
    RECORD_FILE,
    RECORD_MAX,
    TEMP_FILE,
    DirProblem,
    DirProblemKind,
    DirStat,
    Document,
    FdStat,
    Held,
    OsError,
    ReasonToken,
    StatFn,
    StateError,
    StateErrorKind,
    check_ancestor,
    check_dir,
    fd_stat,
    peek,
)


@fieldwise_init
struct Why(ReasonToken):
    var _value: Int

    def as_str(self) -> StaticString:
        return "locked" if self._value == 0 else "state_invalid"


struct Done(Copyable, Document, Movable):
    comptime SCHEMA: UInt32 = 1
    comptime Reason = Why
    var release: String

    def __init__(out self, release: String):
        self.release = release

    @staticmethod
    def locked() -> Why:
        return Why(0)

    @staticmethod
    def state_invalid() -> Why:
        return Why(1)

    def to_json(self) raises -> JsonValue:
        var doc = JsonValue.empty_object()
        doc.set_member("schema", JsonValue.from_u64(1))
        doc.set_member("release", JsonValue.from_string(self.release))
        return doc^

    @staticmethod
    def from_json(value: JsonValue) raises -> Self:
        return Self(value.get("release").as_string())


struct AsRoot(Movable, StatFn):
    def __init__(out self):
        pass

    def stat(mut self, path: String, fd: Int32) raises OsError -> DirStat:
        return DirStat(False, True, 0, 0, 0o700)


def second_open_refused(state: String) -> Bool:
    var stat = AsRoot()
    try:
        _ = Held[Done].open(state, stat)
    except e:
        return e.kind == StateErrorKind.LOCK
    return False


def ancestor_problem(stat: DirStat) -> Optional[DirProblem]:
    try:
        check_ancestor(stat)
    except e:
        return e.copy()
    return None


def main() raises:
    var dir = mkdtemp()
    var state = dir + "/update"
    var stat = AsRoot()
    var held = Held[Done].open_or_make(state, stat)
    assert_false(Bool(held.load()))
    held.save(Done("1.1"))
    assert_equal(held.load().value().release, "1.1")
    # The record is saved through a temporary file renamed over it.
    assert_true(exists(state + "/" + RECORD_FILE))
    assert_false(exists(state + "/" + TEMP_FILE))
    assert_equal(RECORD_MAX, 65536)
    # What the folder really is, read from the descriptor the walk opened.
    assert_true(fd_stat(held.dir_fd()).is_dir)
    var machine = FdStat()
    assert_false(machine.stat(state, held.dir_fd()).is_symlink)
    # A second step is refused while this one holds the folder.
    assert_true(second_open_refused(state))
    assert_equal(peek[Done](state, stat).value().release, "1.1")
    held.delete()
    _ = held^
    check_dir(DirStat(False, True, 0, 0, 0o700))
    # A folder above the state folder that its group can write is refused.
    var problem = ancestor_problem(DirStat(False, True, 0, 0, 0o775)).value().copy()
    assert_true(problem.kind == DirProblemKind.WRITABLE)
    assert_equal(
        String(StateError.ancestor("/var/lib", problem^)),
        "above the state directory, /var/lib: has mode 0775, writable by its"
        + " group or by others",
    )
    remove(state + "/" + LOCK_FILE)
    rmdir(state)
    rmdir(dir)
```

Stop and start a unit. The hook gives the runner; this one answers as
`systemctl` does.

<!-- mojo-hidden from std.testing import assert_equal, assert_false, assert_true -->
```mojo module
from hostkeeper_hook import (
    SYSTEMCTL,
    CommandRunner,
    PortError,
    PortErrorKind,
    RunFailed,
    Streams,
    SystemUnits,
    UnitState,
    Units,
    reads_no_standard_error,
)


struct Systemctl(CommandRunner, Movable):
    var ran: List[String]

    def __init__(out self):
        self.ran = List[String]()

    def run(mut self, program: String, args: List[String]) raises RunFailed -> String:
        self.ran.append(String(" ").join(args))
        return "ActiveState=active\nSubState=running\n"

    def run_in(
        mut self, program: String, args: List[String], env: List[String]
    ) raises RunFailed -> String:
        return self.run(program, args)

    def run_streams(
        mut self,
        program: String,
        args: List[String],
        env: List[String],
        keep: Int,
        limit_ms: Int,
    ) raises RunFailed -> Streams:
        raise reads_no_standard_error(program)


def main() raises:
    assert_equal(String(SYSTEMCTL), "/usr/bin/systemctl")
    var units = SystemUnits(Systemctl())
    var state = units.show("js-agent.service")
    assert_equal(String(state), "active/running")
    units.stop_no_block("js-agent.service")
    assert_equal(units.runner.ran[1], "stop --no-block -- js-agent.service")
    # A unit that failed, or waits to restart after a crash, crashed.
    assert_true(UnitState("failed", "failed").crashed())
    assert_false(state.crashed())
    var err = PortError.parse("no ActiveState")
    assert_true(err.kind == PortErrorKind.PARSE)
    assert_equal(String(err), "no ActiveState")
    assert_equal(
        String(reads_no_standard_error("systemctl")),
        "systemctl: this runner reads no standard error",
    )
```

Read a launchd service. `LaunchUnits` waits on the clock it is given; a test
gives a clock that only counts its pauses.

<!-- mojo-hidden from std.testing import assert_equal, assert_false, assert_true -->
```mojo module
from hostkeeper_hook import (
    LAUNCHCTL,
    SETTLE_READS,
    Clock,
    CommandRunner,
    Gate,
    LaunchUnits,
    MaintenanceStep,
    NoGate,
    RunFailed,
    Streams,
    SystemClock,
    is_plain,
    reads_no_standard_error,
)


struct Launchctl(CommandRunner, Movable):
    def __init__(out self):
        pass

    def run(mut self, program: String, args: List[String]) raises RunFailed -> String:
        if program != LAUNCHCTL or args[0] != "print":
            raise RunFailed("not scripted")
        return "system/js-agent = {\n\tstate = running\n\truns = 1\n}\n"

    def run_in(
        mut self, program: String, args: List[String], env: List[String]
    ) raises RunFailed -> String:
        return self.run(program, args)

    def run_streams(
        mut self,
        program: String,
        args: List[String],
        env: List[String],
        keep: Int,
        limit_ms: Int,
    ) raises RunFailed -> Streams:
        raise reads_no_standard_error(program)


struct Counted(Clock, Movable):
    var pauses: Int

    def __init__(out self):
        self.pauses = 0

    def now_ms(mut self) -> UInt64:
        return 0

    def pause_ms(mut self, ms: UInt64):
        self.pauses += 1


def main() raises:
    var units = LaunchUnits(Launchctl(), Counted())
    assert_true(units.is_active("js-agent"))
    assert_equal(String(units.show("js-agent")), "active/running")
    # A label is a plain file name: this one is refused before anything runs.
    assert_false(units.is_active("../js-agent"))
    assert_equal(units.clock.pauses, 0)
    # `start` reads the service at most this many times to see it begin.
    assert_equal(Int(SETTLE_READS), 10)
    # On the machine, the wall clock: milliseconds since 1970.
    var wall = SystemClock()
    assert_true(wall.now_ms() > 0)

    var gate = NoGate()
    gate.point()
    assert_equal(String(MaintenanceStep.parse("drain")), "drain")
    assert_true(is_plain("/var/lib/js-agent"))
    assert_false(is_plain("/var/lib/../js-agent"))
```

Ask where a release link leads, by real path. A hook's code takes any
`Link`, so a test can give one that never touches the disk.

<!-- mojo-hidden from std.testing import assert_equal, assert_false, assert_true -->
```mojo module
from std.os import makedirs, remove, rmdir
from std.tempfile import mkdtemp
from hostkeeper_hook import (
    Link,
    PortError,
    SystemLink,
    leads_to,
    points_at,
    real_path,
    resolved,
    same_dir,
    swap_link,
)


def current[L: Link](mut port: L, link: String) raises PortError -> String:
    return port.target(link).or_else(String())


def main() raises:
    var dir = real_path(mkdtemp()).value()
    makedirs(dir + "/releases/1.1")
    swap_link(dir + "/current", "releases/1.1")
    assert_equal(resolved(dir + "/current", "releases/1.1"), dir + "/releases/1.1")
    var port = SystemLink()
    assert_true(points_at(port, dir + "/current", dir + "/releases/1.1"))
    assert_true(same_dir(port, dir + "/current", dir + "/releases/./1.1"))
    assert_false(points_at(port, dir + "/current", dir + "/releases"))
    assert_equal(current(port, dir + "/current"), "releases/1.1")
    # Where a link that held this target would lead, before it is made.
    assert_true(leads_to(port, dir + "/next", "releases/1.1", dir + "/releases/1.1"))
    assert_false(leads_to(port, dir + "/next", "releases", dir + "/releases/1.1"))
    remove(dir + "/current")
    rmdir(dir + "/releases/1.1")
    rmdir(dir + "/releases")
    rmdir(dir)
```

The updater reads a step's last line, decides what runs next, and writes the
params file of the next update:

<!-- mojo-hidden from std.testing import assert_equal, assert_false, assert_true -->
```mojo module
from hostkeeper_hook import (
    PROMOTION_CEILING_KEY,
    Class,
    Context,
    Next,
    Outcome,
    Params,
    Phase,
    Scalar,
    ShownActive,
    Step,
    StepReport,
    Verdict,
    next,
    read_systemctl_show,
)


def main() raises:
    # A cleanup that failed and said it can still be undone is rolled back.
    var report = StepReport.read(
        'progress\n{"class":"environment","reversible":true}\n'
    )
    assert_true(report.reversible_stated)
    var ctx = Context()
    ctx.observe(Step.CLEANUP, report)
    assert_equal(
        next(Step.CLEANUP, Outcome.FAILURE, report, ctx),
        Next.rollback(Verdict.failed(Phase.BEFORE_COMMIT, Class.ENVIRONMENT)),
    )
    # A line that leaves `reversible` out is an old hook's: retried, never
    # rolled back.
    var old = StepReport.read('{"class":"release"}')
    assert_false(old.reversible_stated)
    ctx.retries_left = True
    assert_equal(
        next(Step.CLEANUP, Outcome.FAILURE, old, ctx),
        Next.again(Step.CLEANUP, None),
    )
    # The updater writes one params file per update; a dotted key is quoted.
    var params = Params().with_promotion_ceiling_secs(3600)
    params.insert("drain_bound_secs", Scalar.integer(300))
    assert_equal(
        params.to_toml(),
        'drain_bound_secs = 300\n"' + PROMOTION_CEILING_KEY + '" = 3600\n',
    )
    # What `systemctl show` says of a unit.
    var unit = read_systemctl_show(
        "LoadState=loaded\nActiveState=active\nSubState=running\nMainPID=42\n"
    )
    assert_true(unit.active == ShownActive.ACTIVE)
```
