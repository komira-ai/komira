# hostkeeper_hook

The side of hostkeeper's update-hook contract that does not depend on the
service a hook updates, ported from the Rust crate `js-update-hook` of
komira-ai/jobscheduler: the step names, how a step ends (its exit status and
the JSON last line of its output), the locked state folder and its record, the
unit managers over `systemctl` and `launchctl`, the release link swap and the
kill-point gate.

| item | what it is |
|---|---|
| `Step`, `MaintenanceStep`, `UnknownStep` | the step words a hook is run with, and the refusal of any other word |
| `Outcome` | how a step ends: exit 0 (`SUCCESS`), 1 (`FAILURE`), 75 (`DEFERRED`), 76 (`HALT`) |
| `Report`, `Class`, `ReasonToken`, `is_reason_token`, `MAX_REASON_LEN` | the JSON line a step prints last, with the hook's own reason words |
| `Held`, `peek`, `Document`, `StateError`, `check_dir`, `check_ancestor`, `fd_stat`, `FdStat`, `StatFn` | the state folder: checked, locked, its record loaded and saved whole |
| `Units`, `SystemUnits`, `LaunchUnits`, `UnitState`, `PortError` | stop, start and read a unit through `systemctl` or `launchctl` |
| `CommandRunner`, `RunFailed`, `Streams`, `reads_no_standard_error` | how a program is run; the hook gives the runner |
| `swap_link`, `read_link`, `real_path`, `leads_to`, `points_at`, `same_dir`, `Link`, `SystemLink` | the release link and where it leads |
| `Clock`, `SystemClock`, `Gate`, `NoGate` | the time a wait reads, and the points a test stops a step at |
| `is_plain`, the `*_SECS` bounds | a path spelt as its canonical form; the bounds of a step's waits |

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

<!-- mojo-hidden from std.testing import assert_equal -->
```mojo module
from hostkeeper_hook import Class, Outcome, ReasonToken, Report, Step, is_reason_token


@fieldwise_init
struct Why(ReasonToken):
    var _value: Int

    def as_str(self) -> StaticString:
        return "unit_broken"


def main() raises:
    assert_equal(String(Step.parse("cutover")), "cutover")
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
```

Hold the state folder and keep a record in it. The `StatFn` here says every
folder is root's and private; a hook uses `FdStat`, which reads the folder.

<!-- mojo-hidden from std.testing import assert_equal, assert_false, assert_true -->
```mojo module
from std.os import listdir, remove, rmdir
from std.tempfile import mkdtemp
from json import JsonValue
from hostkeeper_hook import (
    DirStat,
    Document,
    Held,
    OsError,
    ReasonToken,
    StatFn,
    StateErrorKind,
    check_dir,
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


def main() raises:
    var dir = mkdtemp()
    var state = dir + "/update"
    var stat = AsRoot()
    var held = Held[Done].open_or_make(state, stat)
    assert_false(Bool(held.load()))
    held.save(Done("1.1"))
    assert_equal(held.load().value().release, "1.1")
    # A second step is refused while this one holds the folder.
    assert_true(second_open_refused(state))
    assert_equal(peek[Done](state, stat).value().release, "1.1")
    held.delete()
    _ = held^
    check_dir(DirStat(False, True, 0, 0, 0o700))
    remove(state + "/lock")
    rmdir(state)
    rmdir(dir)
```

Stop and start a unit. The hook gives the runner; this one answers as
`systemctl` does.

<!-- mojo-hidden from std.testing import assert_equal, assert_true -->
```mojo module
from hostkeeper_hook import CommandRunner, RunFailed, Streams, SystemUnits, Units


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
        raise RunFailed("not used")


def main() raises:
    var units = SystemUnits(Systemctl())
    var state = units.show("js-agent.service")
    assert_equal(String(state), "active/running")
    units.stop_no_block("js-agent.service")
    assert_equal(units.runner.ran[1], "stop --no-block -- js-agent.service")
```

Read a launchd service. `LaunchUnits` waits on the clock it is given; a test
gives a clock that only counts its pauses.

<!-- mojo-hidden from std.testing import assert_equal, assert_false, assert_true -->
```mojo module
from hostkeeper_hook import (
    LAUNCHCTL,
    Clock,
    CommandRunner,
    Gate,
    LaunchUnits,
    MaintenanceStep,
    NoGate,
    RunFailed,
    Streams,
    is_plain,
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
        raise RunFailed("not used")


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

    var gate = NoGate()
    gate.point()
    assert_equal(String(MaintenanceStep.parse("drain")), "drain")
    assert_true(is_plain("/var/lib/js-agent"))
    assert_false(is_plain("/var/lib/../js-agent"))
```

Ask where a release link leads, by real path.

<!-- mojo-hidden from std.testing import assert_equal, assert_false, assert_true -->
```mojo module
from std.os import makedirs, remove, rmdir
from std.tempfile import mkdtemp
from hostkeeper_hook import SystemLink, points_at, real_path, resolved, same_dir, swap_link


def main() raises:
    var dir = real_path(mkdtemp()).value()
    makedirs(dir + "/releases/1.1")
    swap_link(dir + "/current", "releases/1.1")
    assert_equal(resolved(dir + "/current", "releases/1.1"), dir + "/releases/1.1")
    var port = SystemLink()
    assert_true(points_at(port, dir + "/current", dir + "/releases/1.1"))
    assert_true(same_dir(port, dir + "/current", dir + "/releases/./1.1"))
    assert_false(points_at(port, dir + "/current", dir + "/releases"))
    remove(dir + "/current")
    rmdir(dir + "/releases/1.1")
    rmdir(dir + "/releases")
    rmdir(dir)
```
