# =============================================================================
# hostkeeper_hook/launch_units.mojo -- `Units` over `launchctl`, for a Mac:
# the unit is the label of a LaunchDaemon in the system domain (js-agent's is
# `js-agent`), and its plist is `<label>.plist` in `/Library/LaunchDaemons`,
# where the macOS package installs the agent's.
# =============================================================================
#
# | port call       | `launchctl`                                              |
# |-----------------|----------------------------------------------------------|
# | `show`          | `print system/<label>`: its `state`, `last exit code` and |
# |                 | `last terminating signal`                                |
# | `stop_no_block` | `bootout system/<label>`, when `print` finds the service |
# |                 | loaded                                                   |
# | `start`         | `bootstrap system <plist>` when nothing is loaded;       |
# |                 | nothing when it is `running`, `spawning` or `xpcproxy`;  |
# |                 | `kickstart -k` otherwise; the other one of the two once  |
# |                 | when the first fails and `print` then calls for it; then |
# |                 | reads `print` until the service has begun                |
# | `is_active`     | `print system/<label>`: loaded and `state = running`     |
#
# What `show` says. The steps read a unit as systemd words (`active`,
# `inactive`, `failed`, `activating`) and decide from `UnitState.crashed`
# whether a start that went wrong is the release's fault: the binary ran and
# died. launchd has no `failed` and says "not running" for a daemon that
# crashed and sits between two throttle windows as for one that never started,
# so the port reads how the service last ended:
#
# | `state`                              | last ended              | `show`                       |
# |--------------------------------------|-------------------------|------------------------------|
# | `running`                            | (any)                   | `active`, `running`          |
# | `not running`, `exited`, `waiting`   | non-zero code or signal | `failed`, `failed`           |
# | `not running`, `exited`, `waiting`   | exit 0, never, or none  | `inactive`, `dead`           |
# | `spawn scheduled`                    | exit 0                  | `activating`, `start`        |
# | `spawn scheduled`                    | anything else           | `activating`, `auto-restart` |
# | `spawning`, `xpcproxy`               | (any)                   | `activating`, `start`        |
# | `SIGTERMed`                          | (any)                   | `deactivating`, `stop-sigterm` |
# | not loaded (never loaded, or booted out) | -                   | `inactive`, `dead`           |
#
# So a Mac agent that crashes ends `failed` (the release's fault) as it does
# on Linux, and the failures that are not the program's end `inactive`: a
# plist launchd cannot load, or a `bootstrap` that errors, leaves the label
# unloaded; a daemon whose `KeepAlive` gate file is absent is loaded and has
# never run. The exit of an earlier run is ignored while the service runs, and
# a clean exit (the agent exits 0 after it has drained) is not a crash.
#
# Stopping and starting. A stopped daemon is booted out, not only killed: the
# daemon's `KeepAlive` would start it again at once, and a loaded service the
# hook did not stop would also be one the hook could not tell from a stopped
# one. `start` then loads the plist again, and launchd starts the daemon at
# once if its `KeepAlive` condition holds (the package's gate file exists); if
# not, the unit stays `inactive`, as a systemd unit whose
# `ConditionPathExists` fails does.
#
# `launchctl bootout` returns when the service has exited (launchd waits out
# `ExitTimeOut` before it kills the process), so unlike `systemctl stop
# --no-block` the call blocks for as long as the agent takes to exit. A runner
# that bounds its helpers would cut the stop short: the stop is given a runner
# of its own (`with_stop_runner`), whose limit the caller builds from the
# daemon's exit timeout so that it outlasts it. `kickstart -k` of a service
# launchd has scheduled (`spawn scheduled`) waits for the throttle to pass, so
# it runs through that runner too.
#
# `bootstrap` and `kickstart` return before the program has begun: `launchctl
# print` can say "not running" for a moment after either. `start` therefore
# reads the service again, at most `SETTLE_READS` times with a pause between
# the reads, until it is anything but "not running" with the `runs` it had
# before the start, and then returns; it does not wait for the program to be
# healthy (the steps do). A service that is still idle after the reads is left
# to the steps to judge.
#
# When launchd refuses the start. `start` chooses between `bootstrap` and
# `kickstart` from a `print` made just before, and what launchd holds can
# differ by the time the command runs, so the exit status of the command is
# not the verdict: when it fails, `start` reads `print` again, and
#
#   * a service that has begun (`running`, `spawning`, `xpcproxy`) needs
#     nothing: the start succeeds;
#   * a service that now calls for the other command (loaded where it was
#     not: `kickstart -k`; gone where it was loaded: `bootstrap`) gets that
#     command, once, and its outcome is the start's;
#   * otherwise (the same command again, or a `print` that fails or prints no
#     state) the first command's error is the start's error.
#
# `kickstart -k` and the gate file. `kickstart` runs the service "regardless
# of its configured launch conditions" (launchctl(1)), so on a loaded, idle
# agent it bypasses the `KeepAlive` `PathState` condition on the gate file
# that `bootstrap` honours. `with_gate` names the file, and `start` then
# refuses to kick an idle service while the file is absent, with an error
# naming the file. `bootstrap` is not checked: launchd applies the condition
# itself and leaves the daemon idle.
#
# The program is run by its absolute path with no shell, and the label is
# checked before any command: it becomes part of a path and of an argument.
# =============================================================================

from std.os.path import exists

from hostkeeper_hook.ports import Clock, PortError, UnitState, Units
from hostkeeper_hook.runner import CommandRunner, RunFailed
from hostkeeper_hook.step import _debug_quoted

comptime LAUNCHCTL = "/bin/launchctl"
"""The launchd client, by the absolute path it has on a stock system."""

comptime SETTLE_READS = 10
"""How many times `start` reads the service again to see it begin, at most."""

comptime _LAUNCH_DAEMONS_DIR = "/Library/LaunchDaemons"
comptime _NOT_FOUND = "exit status: 113"
comptime _SETTLE_PAUSE_MS: UInt64 = 500
comptime _MAX_LABEL_LEN = 128


@fieldwise_init
struct _Ended(Equatable, ImplicitlyCopyable):
    """How a service last ended."""

    var _value: Int

    comptime CLEANLY = _Ended(0)
    """Exit code 0."""
    comptime BADLY = _Ended(1)
    """A non-zero exit code or a terminating signal."""
    comptime UNKNOWN = _Ended(2)
    """It never exited, or launchd printed no exit code or one that is not a
    number."""

    def __eq__(self, other: Self) -> Bool:
        return self._value == other._value


@fieldwise_init
struct _StartBy(Equatable, ImplicitlyCopyable):
    """How `start` starts the service."""

    var _value: Int

    comptime BOOTSTRAP = _StartBy(0)
    """The domain does not hold the label: `bootstrap` its plist."""
    comptime KICK = _StartBy(1)
    """Loaded and idle: `kickstart -k`."""
    comptime NOTHING = _StartBy(2)
    """Running, or launchd has begun its start: a `kickstart -k` now would
    kill the instance launchd just started."""

    def __eq__(self, other: Self) -> Bool:
        return self._value == other._value


struct _Tried(Movable):
    """What one command of `start` came to: it went through (`ok`), or
    launchd refused it with `why`."""

    var ok: Bool
    var why: String

    def __init__(out self, ok: Bool, var why: String):
        self.ok = ok
        self.why = why^


struct LaunchUnits[R: CommandRunner, C: Clock](Movable, Units):
    """`Units` over `launchctl`, run through the runner it owns."""

    var runner: Self.R
    """Runs `print`, `bootstrap` and, with no stop runner, everything else."""
    var stopper: Optional[Self.R]
    """Runs `bootout`, which waits for the agent to exit, and `kickstart -k`,
    which waits out launchd's throttle; `runner` when none was given."""
    var clock: Self.C
    """Paces the reads that follow a start."""
    var _gate: Optional[String]
    """The file `KeepAlive` waits for; `kickstart` ignores it, so `start`
    checks it."""

    def __init__(out self, var runner: Self.R, var clock: Self.C):
        self.runner = runner^
        self.stopper = None
        self.clock = clock^
        self._gate = None

    def with_stop_runner(var self, var stopper: Self.R) -> Self:
        """Runs `bootout` and `kickstart -k` through `stopper` instead of the
        runner: it must allow the daemon's whole `ExitTimeOut`, which is
        longer than launchd's throttle."""
        self.stopper = Optional[Self.R](stopper^)
        return self^

    def with_gate(var self, var gate: String) -> Self:
        """The file whose existence lets launchd run the daemon (the
        `KeepAlive` path state). With it, `start` refuses to kick an idle
        service while the file is absent."""
        self._gate = Optional[String](gate^)
        return self^

    def gate(self) -> Optional[String]:
        """The file the kickstart waits for, when one was given."""
        return self._gate.copy()

    def _stop_run(mut self, args: List[String]) raises RunFailed -> String:
        if self.stopper:
            return self.stopper.value().run(LAUNCHCTL, args)
        return self.runner.run(LAUNCHCTL, args)

    def _print(mut self, label: String) raises PortError -> Optional[String]:
        """What `launchctl print` printed of the service, `None` if the
        domain does not hold it."""
        var target = "system/" + label
        try:
            var text = self.runner.run(LAUNCHCTL, ["print", target])
            return Optional[String](text^)
        except why:
            if why.message.endswith(_NOT_FOUND):
                return None
            raise PortError.command(why.message)

    def _settle(mut self, unit: String, runs_before: UInt64):
        """Reads the service again, at most `SETTLE_READS` times, until it has
        begun the start that was made. A service that cannot be read ends the
        wait: `show` will say why."""
        for _ in range(SETTLE_READS):
            var idle = False
            try:
                var printed = self._print(unit)
                if printed:
                    idle = _still_idle(printed.value(), runs_before)
            except:
                idle = False
            if not idle:
                return
            self.clock.pause_ms(_SETTLE_PAUSE_MS)

    def _start_by(
        mut self, unit: String, how: _StartBy, printed: Optional[String]
    ) raises PortError -> _Tried:
        """Starts the service by `how`, `printed` being what `launchctl print`
        printed of it just before, and waits for it to begin. The result
        holds launchd's refusal of the command, which `start` looks at again;
        a raise is the port's own refusal (the gate file is absent), which it
        does not."""
        if how == _StartBy.NOTHING:
            return _Tried(True, String())
        var runs_before: UInt64 = 0
        if how == _StartBy.BOOTSTRAP:
            var plist = String(_LAUNCH_DAEMONS_DIR) + "/" + unit + ".plist"
            try:
                _ = self.runner.run(LAUNCHCTL, ["bootstrap", "system", plist])
            except why:
                return _Tried(False, why.message)
        else:
            self._allow_kick(unit)
            if printed:
                runs_before = _runs_of(printed.value())
            try:
                _ = self._stop_run(["kickstart", "-k", "system/" + unit])
            except why:
                return _Tried(False, why.message)
        self._settle(unit, runs_before)
        return _Tried(True, String())

    def _allow_kick(self, unit: String) raises PortError:
        """`kickstart` ignores the `KeepAlive` condition on the gate file:
        refuse it while the file is absent."""
        if self._gate:
            var gate = self._gate.value().copy()
            if not exists(gate):
                raise PortError.command(
                    "not kickstarting "
                    + unit
                    + ": "
                    + gate
                    + " is absent, KeepAlive holds the agent back until it"
                    " exists, and kickstart would run it without"
                )

    def show(mut self, unit: String) raises PortError -> UnitState:
        _check_label(unit)
        var printed = self._print(unit)
        if printed:
            var text = printed.value().copy()
            return _unit_state(_printed_state(text), _ended(text))
        return _unit_state("not running", _Ended.UNKNOWN)

    def stop_no_block(mut self, unit: String) raises PortError:
        _check_label(unit)
        # `bootout` of a label that is not loaded fails, and a stop of a
        # stopped unit is not an error: look first.
        if not self._print(unit):
            return
        # It returns when the agent has exited: through the runner that
        # allows the whole `ExitTimeOut`.
        try:
            _ = self._stop_run(["bootout", "system/" + unit])
        except why:
            raise PortError.command(why.message)

    def start(mut self, unit: String) raises PortError:
        _check_label(unit)
        var before = self._print(unit)
        var first = _how_to_start(before)
        var tried = self._start_by(unit, first, before)
        if tried.ok:
            return
        # launchd's exit status is not the verdict: read what it holds now,
        # and make the other command once when the service no longer calls
        # for the one that was made.
        var now: Optional[String]
        var next: _StartBy
        try:
            now = self._print(unit)
            next = _how_to_start(now)
        except:
            raise PortError.command(tried.why.copy())
        if next == first:
            raise PortError.command(tried.why.copy())
        var second = self._start_by(unit, next, now)
        if second.ok:
            return
        raise PortError.command(second.why.copy())

    def is_active(mut self, unit: String) raises PortError -> Bool:
        try:
            _check_label(unit)
            var printed = self._print(unit)
            if not printed:
                return False
            return _printed_state(printed.value()) == "running"
        except:
            return False


def _is_label_byte(c: Int) -> Bool:
    """A byte a label may hold: visible ASCII but for the two separators, so
    no control character, space, non-ASCII byte (a bidi override reads as
    another name), `/` or `\\`."""
    return (
        (c >= 0x21 and c <= 0x2E)
        or (c >= 0x30 and c <= 0x5B)
        or (c >= 0x5D and c <= 0x7E)
    )


def _check_label(label: String) raises PortError:
    """A label that is one plain file name: it is joined to the directory of
    the plists and becomes part of an argument."""
    var holds = (
        label.byte_length() > 0
        and label.byte_length() <= _MAX_LABEL_LEN
        and label != "."
        and label != ".."
    )
    if holds:
        for b in label.as_bytes():
            if not _is_label_byte(Int(b)):
                holds = False
                break
    if holds:
        return
    raise PortError.command(
        _debug_quoted(label)
        + " is not a launchd label (1 to 128 visible ASCII characters,"
        " no / or \\, not . or ..)"
    )


def _starts_with_whitespace(text: String) -> Bool:
    """Whether the first character of `text` is whitespace as Rust's
    `char::is_whitespace` has it."""
    var b = text.as_bytes()
    var n = len(b)
    if n == 0:
        return False
    var c = Int(b[0])
    if c < 0x80:
        return c == 0x20 or (c >= 0x09 and c <= 0x0D)
    var cp = 0
    if c >= 0xE0 and c < 0xF0 and n >= 3:
        cp = ((c & 0x0F) << 12) | ((Int(b[1]) & 0x3F) << 6) | (Int(b[2]) & 0x3F)
    elif c >= 0xC0 and c < 0xE0 and n >= 2:
        cp = ((c & 0x1F) << 6) | (Int(b[1]) & 0x3F)
    return (
        cp == 0x85
        or cp == 0xA0
        or cp == 0x1680
        or (cp >= 0x2000 and cp <= 0x200A)
        or cp == 0x2028
        or cp == 0x2029
        or cp == 0x202F
        or cp == 0x205F
        or cp == 0x3000
    )


def _service_lines(text: String) -> List[String]:
    """The lines of `launchctl print` output that are properties of the
    service itself, one tab in. The endpoints and event triggers below it
    have `state` lines (and others) of their own, deeper in."""
    var out = List[String]()
    for piece in text.split("\n"):
        var line = String(piece)
        if line.endswith("\r"):
            var cut = line.byte_length() - 1
            var kept = String(line[byte=0:cut])
            line = kept^
        if not line.startswith("\t"):
            continue
        var rest = String(line[byte=1:])
        if _starts_with_whitespace(rest):
            continue
        out.append(rest^)
    return out^


def _property(text: String, key: String) -> Optional[String]:
    """The value of the service's own property `key` (`key = value`), if it
    prints one."""
    for line in _service_lines(text):
        if line.startswith(key):
            var rest = String(line[byte = key.byte_length() :])
            if rest.startswith(" = "):
                return Optional[String](String(rest[byte=3:].strip()))
    return None


def _printed_state(text: String) raises PortError -> String:
    """The `state` of the service itself."""
    var state = _property(text, "state")
    if not state:
        raise PortError.parse("launchctl print printed no state")
    return state.take()


def _parse_magnitude(text: String, signed: Bool) -> Optional[UInt64]:
    """The size of the integer `text` spells as Rust's `parse` reads it: an
    optional sign (`-` only when `signed`), then digits only, in the range of
    `i64` (`signed`) or `u64`. `None` when it does not."""
    var b = text.as_bytes()
    var n = len(b)
    var at = 0
    var negative = False
    if n > 0 and Int(b[0]) == 0x2B:
        at = 1
    elif n > 0 and signed and Int(b[0]) == 0x2D:
        at = 1
        negative = True
    if at >= n:
        return None
    var limit = UInt64.MAX
    if signed:
        limit = UInt64(1) << 63
        if not negative:
            limit -= 1
    var acc: UInt64 = 0
    while at < n:
        var c = Int(b[at])
        if c < 0x30 or c > 0x39:
            return None
        var digit = UInt64(c - 0x30)
        if acc > (limit - digit) // 10:
            return None
        acc = acc * 10 + digit
        at += 1
    return Optional[UInt64](acc)


def _runs_of(text: String) -> UInt64:
    """The `runs` of the service: how many times launchd has started its
    program. Absent, or not a number, is 0."""
    var runs = _property(text, "runs")
    if not runs:
        return 0
    var parsed = _parse_magnitude(runs.value(), False)
    if not parsed:
        return 0
    return parsed.value()


def _is_begun(state: String) -> Bool:
    """Whether launchd runs the service or has begun to."""
    return state == "running" or state == "spawning" or state == "xpcproxy"


def _ended(text: String) -> _Ended:
    """How the service last ended: its exit code (the number before the
    first colon) and its terminating signal."""
    var code = Optional[UInt64]()
    var printed = _property(text, "last exit code")
    if printed:
        var head = String(printed.value().split(":")[0].strip())
        code = _parse_magnitude(head, True)
    var signalled = Bool(_property(text, "last terminating signal"))
    if code and code.value() == 0 and not signalled:
        return _Ended.CLEANLY
    if code or signalled:
        return _Ended.BADLY
    return _Ended.UNKNOWN


def _unit_state(state: String, ended: _Ended) raises PortError -> UnitState:
    """What the steps know of a unit, from the state launchd prints and how
    the service last ended."""
    if state == "running":
        return UnitState("active", "running")
    if state == "not running" or state == "waiting" or state == "exited":
        # The program ran and died: systemd's `failed`, the release's fault.
        if ended == _Ended.BADLY:
            return UnitState("failed", "failed")
        return UnitState("inactive", "dead")
    # A start that is coming after a clean exit is only a start. `xpcproxy`:
    # launchd has forked the job and its exec is under way.
    if state == "spawning" or state == "xpcproxy":
        return UnitState("activating", "start")
    if state == "spawn scheduled":
        if ended == _Ended.CLEANLY:
            return UnitState("activating", "start")
        # Between two starts of a `KeepAlive` daemon that died, the
        # throttle running.
        return UnitState("activating", "auto-restart")
    # launchd sent the job SIGTERM (a `bootout`, or a stop) and waits for it
    # to exit.
    if state == "SIGTERMed":
        return UnitState("deactivating", "stop-sigterm")
    raise PortError.parse(
        "launchctl print printed the unknown state " + _debug_quoted(state)
    )


def _still_idle(text: String, runs_before: UInt64) -> Bool:
    """Whether the service has not begun the start that was made: still "not
    running", with the `runs` it had before."""
    var state: String
    try:
        state = _printed_state(text)
    except:
        return False
    return state == "not running" and not (_runs_of(text) > runs_before)


def _how_to_start(printed: Optional[String]) raises PortError -> _StartBy:
    """What `start` does for a service that `launchctl print` printed as
    `printed` (`None`: the domain does not hold it)."""
    if not printed:
        return _StartBy.BOOTSTRAP
    if _is_begun(_printed_state(printed.value())):
        return _StartBy.NOTHING
    return _StartBy.KICK
