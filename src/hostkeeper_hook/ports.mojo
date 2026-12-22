# =============================================================================
# hostkeeper_hook/ports.mojo -- what a hook's steps do to the machine, as
# ports: the unit manager, time and the kill points.
# =============================================================================
#
# Each port is a small trait with the machine's conformer here and a fake
# beside the tests of the hook that uses it. The steps take the ports and
# never reach for the machine themselves. The release link is the fourth
# port (`link.mojo`); `launchctl`'s unit manager is in `launch_units.mojo`.
#
# Nothing here reads an environment variable. `Gate` is how a test binary's
# fakes tell a conformance harness that a change is about to be made; on the
# machine (`NoGate`) it does nothing.
# =============================================================================

from std.time import sleep

from clock import now_unix_ms

from hostkeeper_hook.runner import CommandRunner, RunFailed

comptime SYSTEMCTL = "/usr/bin/systemctl"
"""The unit manager's client, by the absolute path it has on a stock
system."""


@fieldwise_init
struct PortErrorKind(Equatable, ImplicitlyCopyable, Writable):
    """Which way a port failed."""

    var _value: Int

    comptime COMMAND = PortErrorKind(0)
    """A program could not be run, or exited with a failure."""
    comptime IO = PortErrorKind(1)
    """A file could not be read or written."""
    comptime PARSE = PortErrorKind(2)
    """A program printed what could not be understood."""

    def __eq__(self, other: Self) -> Bool:
        return self._value == other._value

    def write_to(self, mut writer: Some[Writer]):
        if self._value == 0:
            writer.write("command")
        elif self._value == 1:
            writer.write("io")
        else:
            writer.write("parse")


struct PortError(Copyable, Equatable, Movable, Writable):
    """Why a port could not do what was asked of it. It writes its text
    alone, with no prefix."""

    var kind: PortErrorKind
    """Which way it failed."""
    var message: String
    """The text."""

    def __init__(out self, kind: PortErrorKind, var message: String):
        self.kind = kind
        self.message = message^

    @staticmethod
    def command(var message: String) -> PortError:
        return PortError(PortErrorKind.COMMAND, message^)

    @staticmethod
    def io(var message: String) -> PortError:
        return PortError(PortErrorKind.IO, message^)

    @staticmethod
    def parse(var message: String) -> PortError:
        return PortError(PortErrorKind.PARSE, message^)

    def __eq__(self, other: Self) -> Bool:
        return self.kind == other.kind and self.message == other.message

    def write_to(self, mut writer: Some[Writer]):
        writer.write(self.message)


struct UnitState(Copyable, Equatable, Movable, Writable):
    """What the unit manager says of a unit."""

    var active: String
    """`ActiveState`: `active`, `inactive`, `deactivating`, `failed`, ..."""
    var sub: String
    """`SubState`: `running`, `dead`, `stop-sigterm`, ..."""

    def __init__(out self, var active: String, var sub: String):
        self.active = active^
        self.sub = sub^

    def crashed(self) -> Bool:
        """Whether the unit shows that its program ran and died: `failed`, or
        waiting to be started again after a crash (`auto-restart`, as under
        `Restart=on-failure`). Both unit ports map what their manager prints
        onto these two words, so a crash reads the same on a Mac as on Linux
        and the steps blame the release for it, not the host."""
        return self.active == "failed" or self.sub == "auto-restart"

    def __eq__(self, other: Self) -> Bool:
        return self.active == other.active and self.sub == other.sub

    def write_to(self, mut writer: Some[Writer]):
        writer.write(self.active, "/", self.sub)


trait Units(Deinitable, Movable):
    """The unit manager."""

    def show(mut self, unit: String) raises PortError -> UnitState:
        """`ActiveState` and `SubState` of `unit`. Raises when the program
        failed or printed no such properties."""
        ...

    def stop_no_block(mut self, unit: String) raises PortError:
        """Asks `unit` to stop and returns without waiting for it to."""
        ...

    def start(mut self, unit: String) raises PortError:
        """Starts `unit` and returns when the manager has queued the
        start."""
        ...

    def is_active(mut self, unit: String) raises PortError -> Bool:
        """Whether `unit` is active. `systemctl is-active` exits non-zero for
        every other state, and a failure to run it looks the same: a caller
        that must tell the two apart uses `show`. The machine's answer is
        never an error; a fake's may be."""
        ...


struct SystemUnits[R: CommandRunner](Movable, Units):
    """`Units` over `systemctl`, run through the runner it owns. The unit
    comes after `--`, so a name that begins with a hyphen is not read as an
    option."""

    var runner: Self.R
    """The runner every `systemctl` call goes through."""

    def __init__(out self, var runner: Self.R):
        self.runner = runner^

    def show(mut self, unit: String) raises PortError -> UnitState:
        var text: String
        try:
            text = self.runner.run(
                SYSTEMCTL, ["show", "-p", "ActiveState,SubState", "--", unit]
            )
        except why:
            raise PortError.command(why.message)
        var active = _property(text, "ActiveState")
        var sub = _property(text, "SubState")
        return UnitState(active^, sub^)

    def stop_no_block(mut self, unit: String) raises PortError:
        try:
            _ = self.runner.run(SYSTEMCTL, ["stop", "--no-block", "--", unit])
        except why:
            raise PortError.command(why.message)

    def start(mut self, unit: String) raises PortError:
        try:
            _ = self.runner.run(SYSTEMCTL, ["start", "--", unit])
        except why:
            raise PortError.command(why.message)

    def is_active(mut self, unit: String) raises PortError -> Bool:
        try:
            var text = self.runner.run(SYSTEMCTL, ["is-active", "--", unit])
            return String(text.strip()) == "active"
        except:
            return False


def _property(text: String, key: String) raises PortError -> String:
    """The value of `key` in `systemctl show` output (`Key=value` lines, in
    the manager's order). A property printed twice, or with an empty value,
    is refused: the manager prints each of these once and always with a
    state, so either is not its output. Lines end at a line feed, with a
    carriage return before it dropped; any other character, a tab included,
    is part of the line (the standard library's `splitlines` also breaks at
    a tab before Mojo 1.3, and would read a key that follows one)."""
    var prefix = key + "="
    var found = 0
    var first = String()
    for raw in text.split("\n"):
        var line = raw.removesuffix("\r")
        if line.startswith(prefix):
            found += 1
            if found == 1:
                first = String(line[byte=prefix.byte_length() :])
    if found == 0:
        raise PortError.parse("systemctl show printed no " + key)
    if found > 1:
        raise PortError.parse("systemctl show printed " + key + " twice")
    if first == "":
        raise PortError.parse("systemctl show printed an empty " + key)
    return first^


trait Clock(Deinitable, Movable):
    """Time, and waiting for it to pass."""

    def now_ms(mut self) -> UInt64:
        """Milliseconds since the epoch."""
        ...

    def pause_ms(mut self, ms: UInt64):
        """Waits `ms` milliseconds. A fake counts it, moves its time on and
        waits for nothing."""
        ...


struct SystemClock(Clock, Movable):
    """`Clock` on the machine: the wall clock, and a sleep of the thread."""

    def __init__(out self):
        pass

    def now_ms(mut self) -> UInt64:
        # A read the platform refuses is 0 (the clock package); never below.
        return UInt64(max(Int(now_unix_ms()), 0))

    def pause_ms(mut self, ms: UInt64):
        sleep(Float64(ms) / 1000.0)


trait Gate(Deinitable, Movable):
    """A kill point: called before each change a step or a fake makes, so
    that a test binary can stop the step there."""

    def point(mut self):
        """Called before a change."""
        ...


struct NoGate(Gate, Movable):
    """`Gate` on the machine: nothing."""

    def __init__(out self):
        pass

    def point(mut self):
        pass
