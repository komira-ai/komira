# =============================================================================
# hostkeeper_hook/unit_text.mojo -- the readers of what the unit managers
# print: `systemctl show` and `launchctl print`.
# =============================================================================
#
# Two pure functions of the text, as hostkeeper's Rust crates read it
# (`parse_show` of `hostkeeper-observe` and `parse_print` of
# `hostkeeper-launchd`): nothing here runs a program. The texts of their
# errors are the Rust texts, byte for byte.
#
# A `String` is valid UTF-8 by construction, so the Rust reader's refusal of
# output that is not UTF-8 is the caller's, where the bytes become text.
# =============================================================================

from hostkeeper_hook.step import _debug_quoted

comptime SYSTEMCTL_SHOW_PROPERTIES = "--property=ActiveState,SubState,MainPID,LoadState,NRestarts,Result,ExecMainCode,ExecMainStatus"
"""The properties `systemctl show` is asked for, as the one argument the
reader expects the answer of."""

comptime _NOT_A_NUMBER_BOUND = 4294967296


@fieldwise_init
struct UnitTextErrorKind(Equatable, ImplicitlyCopyable, Writable):
    """Which text could not be read, and how."""

    var _value: Int

    comptime SYSTEMCTL_SHOW = UnitTextErrorKind(0)
    """`systemctl show` printed what cannot be read."""
    comptime EMPTY = UnitTextErrorKind(1)
    """`launchctl print` wrote nothing."""
    comptime NO_HEADER = UnitTextErrorKind(2)
    """The first line of `launchctl print` is not `<domain>/<label> = {`."""
    comptime TRUNCATED = UnitTextErrorKind(3)
    """The text ended before the job's closing brace."""
    comptime NO_STATE = UnitTextErrorKind(4)
    """The job has no `state` line."""
    comptime BAD_VALUE = UnitTextErrorKind(5)
    """A line that is read has a value that is not a number."""
    comptime DUPLICATE = UnitTextErrorKind(6)
    """A line that is read is there more than once."""

    def __eq__(self, other: Self) -> Bool:
        return self._value == other._value

    def write_to(self, mut writer: Some[Writer]):
        if self._value == 0:
            writer.write("systemctl_show")
        elif self._value == 1:
            writer.write("empty")
        elif self._value == 2:
            writer.write("no_header")
        elif self._value == 3:
            writer.write("truncated")
        elif self._value == 4:
            writer.write("no_state")
        elif self._value == 5:
            writer.write("bad_value")
        else:
            writer.write("duplicate")


struct UnitTextError(Copyable, Equatable, Movable, Writable):
    """Why a unit manager's text could not be read. It writes its message
    alone, the text the Rust reader gives."""

    var kind: UnitTextErrorKind
    """Which way the text failed to be read."""
    var message: String
    """The text of the error."""
    var key: String
    """`BAD_VALUE` and `DUPLICATE`: the line's key; empty otherwise."""
    var value: String
    """`BAD_VALUE`: the line's value; empty otherwise."""

    def __init__(
        out self,
        kind: UnitTextErrorKind,
        var message: String,
        var key: String,
        var value: String,
    ):
        self.kind = kind
        self.message = message^
        self.key = key^
        self.value = value^

    @staticmethod
    def show(var message: String) -> UnitTextError:
        """A `systemctl show` text that cannot be read."""
        return UnitTextError(
            UnitTextErrorKind.SYSTEMCTL_SHOW, message^, String(), String()
        )

    @staticmethod
    def empty() -> UnitTextError:
        """`launchctl print` wrote nothing."""
        return UnitTextError(
            UnitTextErrorKind.EMPTY,
            String("launchctl print wrote nothing"),
            String(),
            String(),
        )

    @staticmethod
    def no_header() -> UnitTextError:
        """The first line is not a job header."""
        return UnitTextError(
            UnitTextErrorKind.NO_HEADER,
            String("launchctl print did not start with a job header"),
            String(),
            String(),
        )

    @staticmethod
    def truncated() -> UnitTextError:
        """The text ended inside the job."""
        return UnitTextError(
            UnitTextErrorKind.TRUNCATED,
            String(
                "launchctl print ended before the job's closing brace"
            ),
            String(),
            String(),
        )

    @staticmethod
    def no_state() -> UnitTextError:
        """The job has no `state` line."""
        return UnitTextError(
            UnitTextErrorKind.NO_STATE,
            String("launchctl print has no state line"),
            String(),
            String(),
        )

    @staticmethod
    def bad_value(var key: String, var value: String) -> UnitTextError:
        """A line whose value is not a number."""
        var message = (
            "launchctl print has "
            + _debug_quoted(value)
            + " for "
            + _debug_quoted(key)
            + ", which is not a number"
        )
        return UnitTextError(
            UnitTextErrorKind.BAD_VALUE, message^, key^, value^
        )

    @staticmethod
    def duplicate(var key: String) -> UnitTextError:
        """A line that is there more than once."""
        var message = (
            "launchctl print has " + _debug_quoted(key) + " more than once"
        )
        return UnitTextError(
            UnitTextErrorKind.DUPLICATE, message^, key^, String()
        )

    def __eq__(self, other: Self) -> Bool:
        return (
            self.kind == other.kind
            and self.message == other.message
            and self.key == other.key
            and self.value == other.value
        )

    def write_to(self, mut writer: Some[Writer]):
        writer.write(self.message)


# -- shared helpers ------------------------------------------------------------


def _lines(text: String) -> List[String]:
    """The lines of `text` as Rust's `str::lines` has them: split at `\\n`, a
    `\\r` before the `\\n` dropped, no last empty line after a final `\\n`."""
    var pieces = List[String]()
    for piece in text.split("\n"):
        pieces.append(String(piece))
    var out = List[String]()
    var n = len(pieces)
    for i in range(n):
        var line = String(pieces[i])
        if i == n - 1:
            if line.byte_length() > 0:
                out.append(line^)
            continue
        if line.endswith("\r"):
            var cut = line.byte_length() - 1
            var kept = String(line[byte=0:cut])
            line = kept^
        out.append(line^)
    return out^


def _read_int(text: String, low: Int, high: Int) -> Optional[Int]:
    """The integer `text` spells as Rust's `parse` reads one of a type with
    the range `low` to `high`: an optional `+`, or `-` when `low` is below
    0, then digits only. `None` when it is not one or is out of range."""
    var b = text.as_bytes()
    var n = len(b)
    if n == 0:
        return None
    var at = 0
    var negative = False
    var first = Int(b[0])
    if first == 0x2B:
        at = 1
    elif first == 0x2D and low < 0:
        at = 1
        negative = True
    if at == n:
        return None
    var acc = 0
    while at < n:
        var c = Int(b[at])
        if c < 0x30 or c > 0x39:
            return None
        acc = acc * 10 + (c - 0x30)
        if acc > _NOT_A_NUMBER_BOUND:
            return None
        at += 1
    var value = acc
    if negative:
        value = -acc
    if value < low or value > high:
        return None
    return Optional[Int](value)


def _same(a: Optional[Int], b: Optional[Int]) -> Bool:
    """Whether two optional numbers are both none or the same number."""
    if a:
        if not b:
            return False
        return a.value() == b.value()
    return not b


def _optional_text(value: Optional[Int]) -> String:
    """`Some(5)` or `None`, as Rust's `{:?}` writes an option."""
    if value:
        return "Some(" + String(value.value()) + ")"
    return String("None")


# -- systemctl show -------------------------------------------------------------


@fieldwise_init
struct ShownActive(Equatable, ImplicitlyCopyable, Writable):
    """The `ActiveState` of a unit as the observer reads it. `active`,
    `reloading` and `refreshing` are all `ACTIVE`; a unit that is not loaded
    is `NOT_FOUND` whatever its `ActiveState` says."""

    var _value: Int

    comptime ACTIVE = ShownActive(0)
    """Running (`active`, `reloading` or `refreshing`)."""
    comptime INACTIVE = ShownActive(1)
    """`inactive`."""
    comptime FAILED = ShownActive(2)
    """`failed`."""
    comptime ACTIVATING = ShownActive(3)
    """`activating`."""
    comptime DEACTIVATING = ShownActive(4)
    """`deactivating`."""
    comptime NOT_FOUND = ShownActive(5)
    """`LoadState=not-found`."""

    def __eq__(self, other: Self) -> Bool:
        return self._value == other._value

    def write_to(self, mut writer: Some[Writer]):
        if self._value == 0:
            writer.write("active")
        elif self._value == 1:
            writer.write("inactive")
        elif self._value == 2:
            writer.write("failed")
        elif self._value == 3:
            writer.write("activating")
        elif self._value == 4:
            writer.write("deactivating")
        else:
            writer.write("not_found")


struct ShownRestarts(Copyable, Equatable, Movable, Writable):
    """How a unit has restarted, as systemd counts it."""

    var count: Int
    """`NRestarts`."""
    var result: String
    """`Result`, the last result; empty when it is not printed."""
    var exit_status: Optional[Int]
    """`ExecMainStatus` when `ExecMainCode` is 1 (the main process exited by
    itself); none for a signal, no exit yet, or no code printed."""

    def __init__(
        out self, count: Int, var result: String, exit_status: Optional[Int]
    ):
        self.count = count
        self.result = result^
        self.exit_status = exit_status

    def __eq__(self, other: Self) -> Bool:
        return (
            self.count == other.count
            and self.result == other.result
            and _same(self.exit_status, other.exit_status)
        )

    def write_to(self, mut writer: Some[Writer]):
        writer.write(
            "ShownRestarts { count: ",
            self.count,
            ", result: ",
            _debug_quoted(self.result),
            ", exit_status: ",
            _optional_text(self.exit_status),
            " }",
        )


struct ShownUnit(Copyable, Equatable, Movable, Writable):
    """What `systemctl show` says of a unit."""

    var active: ShownActive
    """The state, with `NOT_FOUND` for a unit that is not loaded."""
    var sub: String
    """`SubState`, as printed."""
    var main_pid: Optional[Int]
    """`MainPID`; none when it is 0."""
    var restarts: Optional[ShownRestarts]
    """The unit's restarts; none for a unit that is not found or prints no
    `NRestarts`."""

    def __init__(
        out self,
        active: ShownActive,
        var sub: String,
        main_pid: Optional[Int],
        var restarts: Optional[ShownRestarts],
    ):
        self.active = active
        self.sub = sub^
        self.main_pid = main_pid
        self.restarts = restarts^

    def __eq__(self, other: Self) -> Bool:
        if not (
            self.active == other.active
            and self.sub == other.sub
            and _same(self.main_pid, other.main_pid)
        ):
            return False
        if self.restarts:
            if not other.restarts:
                return False
            return self.restarts.value() == other.restarts.value()
        return not other.restarts

    def write_to(self, mut writer: Some[Writer]):
        writer.write(
            "ShownUnit { active: ",
            self.active,
            ", sub: ",
            _debug_quoted(self.sub),
            ", main_pid: ",
            _optional_text(self.main_pid),
            ", restarts: ",
        )
        if self.restarts:
            writer.write("Some(", self.restarts.value(), ")")
        else:
            writer.write("None")
        writer.write(" }")


def _lookup(
    keys: List[String], values: List[String], key: String
) -> Optional[String]:
    """The value of the last line that has `key`, as a map keeps the last of
    a duplicated key."""
    var i = len(keys) - 1
    while i >= 0:
        if keys[i] == key:
            return Optional[String](String(values[i]))
        i -= 1
    return None


def _required(
    keys: List[String], values: List[String], key: String
) raises UnitTextError -> String:
    """The value of `key`, or the error that says `systemctl show` printed
    none."""
    var found = _lookup(keys, values, key)
    if not found:
        raise UnitTextError.show("systemctl show printed no " + key)
    return found.take()


def _exit_status(
    keys: List[String], values: List[String]
) raises UnitTextError -> Optional[Int]:
    """The main process's exit code: `ExecMainStatus` when `ExecMainCode` is
    1 (the process exited by itself), none for any other code or none
    printed."""
    var code = _lookup(keys, values, "ExecMainCode")
    if not code:
        return None
    if code.value() != "1":
        return None
    var status = String()
    var printed = _lookup(keys, values, "ExecMainStatus")
    if printed:
        status = printed.take()
    var parsed = _read_int(status, -2147483648, 2147483647)
    if not parsed:
        raise UnitTextError.show(
            "ExecMainStatus " + _debug_quoted(status) + " is not a number"
        )
    return parsed


def read_systemctl_show(text: String) raises UnitTextError -> ShownUnit:
    """The unit's state from the text of `systemctl show` of
    `SYSTEMCTL_SHOW_PROPERTIES`. Each line is split at its first `=`; a line
    with none is ignored; of a key printed twice the last counts. A missing
    `LoadState`, `ActiveState`, `SubState` or `MainPID`, a `MainPID`,
    `NRestarts` or (with `ExecMainCode=1`) `ExecMainStatus` that is not a
    number, and an `ActiveState` the observer does not know are errors,
    never a state."""
    var keys = List[String]()
    var values = List[String]()
    for line in _lines(text):
        var at = line.find("=").or_else(-1)
        if at < 0:
            continue
        keys.append(String(line[byte=0:at]))
        values.append(String(line[byte = at + 1 :]))
    var load = _required(keys, values, "LoadState")
    var word = _required(keys, values, "ActiveState")
    var sub = _required(keys, values, "SubState")
    var pid = _required(keys, values, "MainPID")
    var main_pid = _read_int(pid, 0, 4294967295)
    if not main_pid:
        raise UnitTextError.show(
            "MainPID " + _debug_quoted(pid) + " is not a number"
        )
    var active = ShownActive.NOT_FOUND
    if load == "not-found":
        active = ShownActive.NOT_FOUND
    elif word == "active" or word == "reloading" or word == "refreshing":
        active = ShownActive.ACTIVE
    elif word == "inactive":
        active = ShownActive.INACTIVE
    elif word == "failed":
        active = ShownActive.FAILED
    elif word == "activating":
        active = ShownActive.ACTIVATING
    elif word == "deactivating":
        active = ShownActive.DEACTIVATING
    else:
        raise UnitTextError.show(
            "ActiveState "
            + _debug_quoted(word)
            + " is not one this daemon knows"
        )
    var restarts = Optional[ShownRestarts]()
    var printed = _lookup(keys, values, "NRestarts")
    if Bool(printed) and not (active == ShownActive.NOT_FOUND):
        var count = _read_int(printed.value(), 0, 4294967295)
        if not count:
            raise UnitTextError.show(
                "NRestarts "
                + _debug_quoted(printed.value())
                + " is not a number"
            )
        var result = String()
        var last = _lookup(keys, values, "Result")
        if last:
            result = last.take()
        var exit_status = _exit_status(keys, values)
        restarts = Optional[ShownRestarts](
            ShownRestarts(count.value(), result^, exit_status)
        )
    var shown_pid = Optional[Int]()
    if main_pid.value() != 0:
        shown_pid = main_pid
    return ShownUnit(active, sub^, shown_pid, restarts^)


# -- launchctl print ------------------------------------------------------------


@fieldwise_init
struct JobStateKind(Equatable, ImplicitlyCopyable, Writable):
    """Which of the words `launchctl print` gives a job's `state` is known."""

    var _value: Int

    comptime RUNNING = JobStateKind(0)
    """`running`: the job has a process."""
    comptime WAITING = JobStateKind(1)
    """`waiting`: loaded, with no process, waiting for a trigger."""
    comptime SPAWN_SCHEDULED = JobStateKind(2)
    """`spawn scheduled`: launchd is about to start the job."""
    comptime SPAWNING = JobStateKind(3)
    """`xpcproxy`: launchd's spawn helper runs, before the job's program."""
    comptime NOT_RUNNING = JobStateKind(4)
    """`not running` or `exited`: loaded, with no process."""
    comptime OTHER = JobStateKind(5)
    """Any other word, kept as printed."""

    def __eq__(self, other: Self) -> Bool:
        return self._value == other._value

    def write_to(self, mut writer: Some[Writer]):
        if self._value == 0:
            writer.write("running")
        elif self._value == 1:
            writer.write("waiting")
        elif self._value == 2:
            writer.write("spawn_scheduled")
        elif self._value == 3:
            writer.write("spawning")
        elif self._value == 4:
            writer.write("not_running")
        else:
            writer.write("other")


struct JobState(Copyable, Equatable, Movable, Writable):
    """The state `launchctl print` gives a job: one of the known words, or
    `OTHER` with the word as printed (the set is open)."""

    var kind: JobStateKind
    """Which known state it is, `OTHER` for none."""
    var other: String
    """`OTHER`: the word as printed; empty otherwise."""

    def __init__(out self, kind: JobStateKind):
        self.kind = kind
        self.other = String()

    def __init__(out self, kind: JobStateKind, var other: String):
        self.kind = kind
        self.other = other^

    @staticmethod
    def from_word(word: String) -> JobState:
        """The state of the printed word `word`, exactly."""
        if word == "running":
            return JobState(JobStateKind.RUNNING)
        if word == "waiting":
            return JobState(JobStateKind.WAITING)
        if word == "spawn scheduled":
            return JobState(JobStateKind.SPAWN_SCHEDULED)
        if word == "xpcproxy":
            return JobState(JobStateKind.SPAWNING)
        if word == "not running" or word == "exited":
            return JobState(JobStateKind.NOT_RUNNING)
        return JobState(JobStateKind.OTHER, String(word))

    def word(self) -> String:
        """The word launchd prints for this state (`not running` for both
        `not running` and `exited`)."""
        if self.kind == JobStateKind.RUNNING:
            return "running"
        if self.kind == JobStateKind.WAITING:
            return "waiting"
        if self.kind == JobStateKind.SPAWN_SCHEDULED:
            return "spawn scheduled"
        if self.kind == JobStateKind.SPAWNING:
            return "xpcproxy"
        if self.kind == JobStateKind.NOT_RUNNING:
            return "not running"
        return String(self.other)

    def __eq__(self, other: Self) -> Bool:
        return self.kind == other.kind and self.other == other.other

    def write_to(self, mut writer: Some[Writer]):
        writer.write(self.kind)
        if self.kind == JobStateKind.OTHER:
            writer.write("(", _debug_quoted(self.other), ")")


struct PrintedJob(Copyable, Equatable, Movable, Writable):
    """What `launchctl print` says of a loaded job."""

    var state: JobState
    """The job's state."""
    var pid: Optional[Int]
    """The process id, while the job has a process."""
    var last_exit_status: Optional[Int]
    """The exit code of the last run; none when it never exited or a signal
    ended it."""
    var last_terminating_signal: Optional[Int]
    """The signal that ended the last run, when one did."""
    var runs: Optional[Int]
    """How many times launchd has spawned the job since it was loaded; none
    when the line is not printed."""

    def __init__(
        out self,
        var state: JobState,
        pid: Optional[Int],
        last_exit_status: Optional[Int],
        last_terminating_signal: Optional[Int],
        runs: Optional[Int],
    ):
        self.state = state^
        self.pid = pid
        self.last_exit_status = last_exit_status
        self.last_terminating_signal = last_terminating_signal
        self.runs = runs

    def __eq__(self, other: Self) -> Bool:
        return (
            self.state == other.state
            and _same(self.pid, other.pid)
            and _same(self.last_exit_status, other.last_exit_status)
            and _same(
                self.last_terminating_signal, other.last_terminating_signal
            )
            and _same(self.runs, other.runs)
        )

    def write_to(self, mut writer: Some[Writer]):
        writer.write(
            "PrintedJob { state: ",
            self.state,
            ", pid: ",
            _optional_text(self.pid),
            ", last_exit_status: ",
            _optional_text(self.last_exit_status),
            ", last_terminating_signal: ",
            _optional_text(self.last_terminating_signal),
            ", runs: ",
            _optional_text(self.runs),
            " }",
        )


def _words(first: String, second: String = "") -> List[String]:
    """The keys `first` and, when given, `second`."""
    var out = List[String]()
    out.append(String(first))
    if second.byte_length() > 0:
        out.append(String(second))
    return out^


def _once(
    keys: List[String], wanted: List[String]
) raises UnitTextError -> Int:
    """The index of the one line whose key is among `wanted`, -1 when there
    is none; a second such line is the error naming its key."""
    var hit = -1
    for i in range(len(keys)):
        var is_wanted = False
        for key in wanted:
            if keys[i] == key:
                is_wanted = True
        if not is_wanted:
            continue
        if hit >= 0:
            raise UnitTextError.duplicate(String(keys[i]))
        hit = i
    return hit


def _number(
    key: String, value: String, digits: String, low: Int, high: Int
) raises UnitTextError -> Int:
    """The integer in `digits` (trimmed) read for the line `key = value`."""
    var parsed = _read_int(String(digits.strip()), low, high)
    if not parsed:
        raise UnitTextError.bad_value(String(key), String(value))
    return parsed.value()


def read_launchctl_print(text: String) raises UnitTextError -> PrintedJob:
    """The job's state and, when printed, its process id, last exit code,
    last terminating signal and runs, from the text of `launchctl print
    system/<label>`. Only the lines directly inside the job's braces are
    read; nested blocks are skipped whole and lines not known are ignored."""
    var lines = List[String]()
    for raw in _lines(text):
        var trimmed = String(raw.strip())
        if trimmed.byte_length() > 0:
            lines.append(trimmed^)
    if len(lines) == 0:
        raise UnitTextError.empty()
    if not lines[0].endswith(" = {"):
        raise UnitTextError.no_header()
    var depth = 1
    var keys = List[String]()
    var values = List[String]()
    for i in range(1, len(lines)):
        var line = String(lines[i])
        var inside = depth == 1
        if line == "}":
            depth -= 1
        elif line.endswith("{"):
            depth += 1
        elif inside:
            var at = line.find(" = ").or_else(-1)
            if at >= 0:
                keys.append(String(line[byte=0:at].strip()))
                values.append(String(line[byte = at + 3 :].strip()))
        if depth == 0:
            break
    if depth != 0:
        raise UnitTextError.truncated()

    var state_at = _once(keys, _words("state"))
    if state_at < 0:
        raise UnitTextError.no_state()

    var pid = Optional[Int]()
    var pid_at = _once(keys, _words("pid"))
    if pid_at >= 0:
        pid = Optional[Int](
            _number(
                keys[pid_at], values[pid_at], values[pid_at], 0, 4294967295
            )
        )

    var last_exit_status = Optional[Int]()
    var exit_at = _once(
        keys, _words("last exit code", "last exit status")
    )
    if exit_at >= 0 and values[exit_at] != "(never exited)":
        var value = String(values[exit_at])
        var digits = String(value)
        var colon = value.find(":").or_else(-1)
        if colon >= 0:
            digits = String(value[byte=0:colon])
        last_exit_status = Optional[Int](
            _number(keys[exit_at], value, digits, -2147483648, 2147483647)
        )

    var last_terminating_signal = Optional[Int]()
    var signal_at = _once(keys, _words("last terminating signal"))
    if signal_at >= 0:
        var value = String(values[signal_at])
        var digits = String(value)
        var colon = value.rfind(":").or_else(-1)
        if colon >= 0:
            digits = String(value[byte = colon + 1 :])
        last_terminating_signal = Optional[Int](
            _number(keys[signal_at], value, digits, -2147483648, 2147483647)
        )

    var runs = Optional[Int]()
    var runs_at = _once(keys, _words("runs"))
    if runs_at >= 0:
        runs = Optional[Int](
            _number(
                keys[runs_at], values[runs_at], values[runs_at], 0, 4294967295
            )
        )

    return PrintedJob(
        JobState.from_word(values[state_at]),
        pid,
        last_exit_status,
        last_terminating_signal,
        runs,
    )
