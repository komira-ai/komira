# =============================================================================
# parse.mojo: the text of cgroup v2 files, as plain values
# =============================================================================
#
# Pure: every function here takes the text a file holds and returns values, so
# every shape of the text is checked from literals. `Cgroup` (tree.mojo) reads
# the files and calls these.
#
# - `own_cgroup_of`: the `0::<path>` line of `/proc/self/cgroup`.
# - `parent_of`: the parent of a cgroup's name (`/a/b` -> `/a`).
# - `parse_cpu_max` and `format_cpu_max`: `cpu.max`, `<quota> <period>` or
#   `max <period>`, in microseconds.
# - `parse_limit` and `format_limit`: a memory file that holds a number of
#   bytes or `max` (`memory.max`, `memory.high`, `memory.swap.max`), and the
#   one number of `memory.current` or `memory.peak` (`parse_count`).
# - `parse_memory_events`: the counters of `memory.events`.
# - `parse_cpu_stat`: the counters of `cpu.stat`.
# - `parse_pressure`: the `some` and `full` lines of a pressure file
#   (`cpu.pressure`, `memory.pressure`, `io.pressure`).
#
# The flat-keyed files (`memory.events`, `cpu.stat`) are `<key> <value>`
# lines. A key the kernel adds later is skipped, so a newer kernel's file
# still parses.
# =============================================================================

from cgroup.error import CgroupError, CgroupErrorKind

comptime _TAB = 9
comptime _NEWLINE = 10
comptime _CR = 13
comptime _SPACE = 32
comptime _DOT = 46
comptime _SLASH = 47
comptime _ZERO = 48
comptime _NINE = 57

# The largest whole part of a pressure average that still fits hundredths of
# a percent in a UInt32 (the kernel writes at most 100.00).
comptime _AVG_WHOLE_MAX = UInt64(42_949_671)


@fieldwise_init
struct CpuMax(Copyable, Movable):
    """`cpu.max`: the CPU time the cgroup may use in each period, both in
    microseconds. `quota_us` is `None` when the file says `max` (no quota)."""

    var quota_us: Optional[UInt64]
    var period_us: UInt64


@fieldwise_init
struct MemoryEvents(Copyable, Movable):
    """The counters of `memory.events`, which count this cgroup and every
    cgroup below it. An event is counted at the cgroup whose limit caused it
    and at that cgroup's ancestors, never at its children."""

    # Times usage went below `memory.low` protection and was reclaimed.
    var low: UInt64
    # Times usage went over `memory.high` and was throttled.
    var high: UInt64
    # Times usage reached `memory.max`.
    var max: UInt64
    # Times the OOM killer was invoked because a limit here or below could
    # not be met.
    var oom: UInt64
    # Processes here or below that any OOM killer killed.
    var oom_kill: UInt64
    # Times a whole cgroup was killed by the OOM killer (`memory.oom.group`);
    # `None` on a kernel before 5.17, which does not write it.
    var oom_group_kill: Optional[UInt64]


@fieldwise_init
struct CpuStat(Copyable, Movable):
    """The counters of `cpu.stat`. A field is `None` when its line is not
    there or its value is not a number: the throttling counters are written
    only when the `cpu` controller is enabled for the cgroup."""

    # CPU time of every process in the cgroup, in microseconds.
    var usage_usec: Optional[UInt64]
    # Of that, the time in user mode.
    var user_usec: Optional[UInt64]
    # Of that, the time in the kernel.
    var system_usec: Optional[UInt64]
    # The bandwidth periods the cgroup ran in (0 without a `cpu.max` quota).
    var nr_periods: Optional[UInt64]
    # The periods it was throttled in.
    var nr_throttled: Optional[UInt64]
    # The time it spent throttled, in microseconds.
    var throttled_usec: Optional[UInt64]


@fieldwise_init
struct PressureLine(Copyable, Movable):
    """One line of a pressure file: the share of time tasks stalled, averaged
    over 10, 60 and 300 seconds, in hundredths of a percent (`1.23` is 123;
    digits past the second decimal are dropped), and the total time stalled,
    in microseconds."""

    var avg10_centi: UInt32
    var avg60_centi: UInt32
    var avg300_centi: UInt32
    var total_usec: UInt64


@fieldwise_init
struct Pressure(Copyable, Movable):
    """A pressure file: `some` (some task stalled) and `full` (every task
    stalled). A line is `None` when it is not there or does not parse; the
    `cpu.pressure` of a kernel before 5.13 has no `full` line."""

    var some: Optional[PressureLine]
    var full: Optional[PressureLine]


def _lines(text: String) -> List[String]:
    """The lines of `text`, split at each newline; a last line with no newline
    is kept."""
    var out = List[String]()
    var bs = text.as_bytes()
    var n = text.byte_length()
    var start = 0
    for i in range(n):
        if Int(bs[i]) == _NEWLINE:
            out.append(String(text[byte=start:i]))
            start = i + 1
    if start < n:
        out.append(String(text[byte=start:n]))
    return out^


def _fields(line: String) -> List[String]:
    """The words of `line`, split at runs of spaces and tabs."""
    var out = List[String]()
    var bs = line.as_bytes()
    var n = line.byte_length()
    var start = -1
    for i in range(n):
        var c = Int(bs[i])
        if c == _SPACE or c == _TAB:
            if start >= 0:
                out.append(String(line[byte=start:i]))
                start = -1
        elif start < 0:
            start = i
    if start >= 0:
        out.append(String(line[byte=start:n]))
    return out^


def _parse_u64(text: String) -> Optional[UInt64]:
    """`text` as a decimal number: one or more digits and nothing else, at
    most `UInt64.MAX`; `None` otherwise."""
    var n = text.byte_length()
    if n == 0:
        return None
    var bs = text.as_bytes()
    var value = UInt64(0)
    for i in range(n):
        var c = Int(bs[i])
        if c < _ZERO or c > _NINE:
            return None
        var digit = UInt64(c - _ZERO)
        if value > (UInt64.MAX - digit) // 10:
            return None
        value = value * 10 + digit
    return value


def _quoted(text: String) -> String:
    return "'" + text + "'"


def _without_newline(text: String) -> String:
    """`text` without one trailing newline."""
    var n = text.byte_length()
    if n > 0 and Int(text.as_bytes()[n - 1]) == _NEWLINE:
        return String(text[byte = 0 : n - 1])
    return text.copy()


def own_cgroup_of(text: String) -> Optional[String]:
    """The cgroup a process is in, from the text of its `/proc/<pid>/cgroup`:
    what follows `0::` on the line that starts with it (the cgroup v2 line),
    to the end of that line, without a carriage return. The name starts with
    `/`, the root of the cgroup mount; it is copied byte for byte, so a name
    with bytes above 0x7f comes back unchanged.

    Args:
        text: The text of `/proc/self/cgroup`.

    Returns:
        The cgroup's name, or `None` when no line starts with `0::` (a host
        that runs cgroup v1 alone).
    """
    var lines = _lines(text)
    for i in range(len(lines)):
        if lines[i].startswith("0::"):
            var n = lines[i].byte_length()
            if Int(lines[i].as_bytes()[n - 1]) == _CR:
                n -= 1
            return String(lines[i][byte=3:n])
    return None


def parent_of(name: String) -> String:
    """The name of the cgroup above the cgroup `name`: everything before its
    last `/`. The root (`/`), an empty name and a name with no `/` after its
    first byte have the root as their parent. Copied byte for byte.

    Args:
        name: A cgroup's name, as `own_cgroup_of` gives it.

    Returns:
        The parent's name: `/a/b` gives `/a`, `/a` gives `/`.
    """
    var bs = name.as_bytes()
    var last = 0
    for i in range(name.byte_length()):
        if Int(bs[i]) == _SLASH:
            last = i
    if last == 0:
        return String("/")
    return String(name[byte=0:last])


def parse_cpu_max(text: String) -> Optional[CpuMax]:
    """The text of `cpu.max`: `<quota> <period>` or `max <period>`, one or
    more spaces between them, and nothing else but a trailing newline.

    Args:
        text: The text of a `cpu.max` file.

    Returns:
        The quota and period; `None` when the text is not of that shape, a
        number does not fit a UInt64, or the period is 0.
    """
    var words = _fields(_without_newline(text))
    if len(words) != 2 or text.startswith(" ") or text.startswith("\t"):
        return None
    var period = _parse_u64(words[1])
    if not period or period.value() == 0:
        return None
    if words[0] == "max":
        return CpuMax(None, period.value())
    var quota = _parse_u64(words[0])
    if not quota:
        return None
    return CpuMax(quota.value(), period.value())


def format_cpu_max(value: CpuMax) -> String:
    """The text written to `cpu.max` for `value`: `<quota> <period>`, or
    `max <period>` when there is no quota."""
    var quota = String("max")
    if value.quota_us:
        quota = String(value.quota_us.value())
    return quota + " " + String(value.period_us)


def parse_limit(text: String, path: String) raises CgroupError -> Optional[UInt64]:
    """The text of a memory limit file (`memory.max`, `memory.high`,
    `memory.swap.max`): a number of bytes, or `max` for no limit, and a
    trailing newline.

    Args:
        text: The file's text.
        path: The file, for the error.

    Returns:
        The limit in bytes, or `None` for `max`.

    Raises:
        CgroupError: `PARSE`, when the text is neither.
    """
    var word = _without_newline(text)
    if word == "max":
        return None
    return parse_count(text, path)


def format_limit(limit: Optional[UInt64]) -> String:
    """The text written to a memory limit file: the number of bytes, or `max`
    for `None` (no limit)."""
    if limit:
        return String(limit.value())
    return String("max")


def parse_count(text: String, path: String) raises CgroupError -> UInt64:
    """The text of a file that holds one number (`memory.current`,
    `memory.peak`) and a trailing newline.

    Raises:
        CgroupError: `PARSE`, when the text is not a number.
    """
    var value = _parse_u64(_without_newline(text))
    if not value:
        raise CgroupError(
            CgroupErrorKind.PARSE, path.copy(), "not a number: " + _quoted(text)
        )
    return value.value()


def _counter(words: List[String], key: String) -> Optional[String]:
    """The value of `key` among the `<key> <value>` lines split into `words`
    (two words a line), the first one if the key is there twice."""
    for i in range(0, len(words) - 1, 2):
        if words[i] == key:
            return words[i + 1].copy()
    return None


def _flat_keyed(text: String) -> List[String]:
    """The keys and values of a flat-keyed file, two words a line: a line
    that is not two words is left out."""
    var out = List[String]()
    var lines = _lines(text)
    for i in range(len(lines)):
        var words = _fields(lines[i])
        if len(words) == 2:
            out.append(words[0].copy())
            out.append(words[1].copy())
    return out^


def _required(
    words: List[String], key: String, path: String
) raises CgroupError -> UInt64:
    var value = _counter(words, key)
    if not value:
        raise CgroupError(
            CgroupErrorKind.PARSE, path.copy(), "no " + key + " count"
        )
    var n = _parse_u64(value.value())
    if not n:
        raise CgroupError(
            CgroupErrorKind.PARSE,
            path.copy(),
            key + " is not a number: " + _quoted(value.value()),
        )
    return n.value()


def parse_memory_events(
    text: String, path: String
) raises CgroupError -> MemoryEvents:
    """The counters of a `memory.events` file.

    `low`, `high`, `max`, `oom` and `oom_kill` must be there and be numbers
    (every kernel with the memory controller of cgroup v2 writes them);
    `oom_group_kill` may be absent. Any other key is skipped.

    Args:
        text: The file's text.
        path: The file, for the error.

    Returns:
        The counters.

    Raises:
        CgroupError: `PARSE`, naming the counter that is missing or not a
            number.
    """
    var words = _flat_keyed(text)
    var group: Optional[UInt64] = None
    var group_text = _counter(words, "oom_group_kill")
    if group_text:
        group = _parse_u64(group_text.value())
        if not group:
            raise CgroupError(
                CgroupErrorKind.PARSE,
                path.copy(),
                "oom_group_kill is not a number: "
                + _quoted(group_text.value()),
            )
    return MemoryEvents(
        _required(words, "low", path),
        _required(words, "high", path),
        _required(words, "max", path),
        _required(words, "oom", path),
        _required(words, "oom_kill", path),
        group^,
    )


def _optional(words: List[String], key: String) -> Optional[UInt64]:
    var value = _counter(words, key)
    if not value:
        return None
    return _parse_u64(value.value())


def parse_cpu_stat(text: String) -> CpuStat:
    """The counters of a `cpu.stat` file. A counter whose line is missing,
    or whose value is not a number, is `None`; other keys are skipped."""
    var words = _flat_keyed(text)
    return CpuStat(
        _optional(words, "usage_usec"),
        _optional(words, "user_usec"),
        _optional(words, "system_usec"),
        _optional(words, "nr_periods"),
        _optional(words, "nr_throttled"),
        _optional(words, "throttled_usec"),
    )


def _avg_centi(text: String) -> Optional[UInt32]:
    """A pressure average (`1.23`, `100.00`, `5`) in hundredths of a percent;
    digits past the second decimal are dropped. `None` unless it is digits,
    optionally a dot and more digits."""
    var dot = -1
    var tb = text.as_bytes()
    for i in range(text.byte_length()):
        if dot < 0 and Int(tb[i]) == _DOT:
            dot = i
    var whole_text = text.copy()
    var fraction = String("")
    if dot >= 0:
        whole_text = String(text[byte=0:dot])
        fraction = String(text[byte = dot + 1 : text.byte_length()])
    var whole = _parse_u64(whole_text)
    if not whole or whole.value() > _AVG_WHOLE_MAX:
        return None
    var centi = UInt64(0)
    var bs = fraction.as_bytes()
    for i in range(fraction.byte_length()):
        var c = Int(bs[i])
        if c < _ZERO or c > _NINE:
            return None
        if i == 0:
            centi += UInt64(c - _ZERO) * 10
        elif i == 1:
            centi += UInt64(c - _ZERO)
    return UInt32(whole.value() * 100 + centi)


def _pressure_line(words: List[String]) -> Optional[PressureLine]:
    """The line `<kind> avg10=<a> avg60=<a> avg300=<a> total=<n>` split into
    `words`, the kind already checked: all four fields must be there and
    parse, in any order; another field is skipped."""
    var avg10: Optional[UInt32] = None
    var avg60: Optional[UInt32] = None
    var avg300: Optional[UInt32] = None
    var total: Optional[UInt64] = None
    for i in range(1, len(words)):
        if words[i].startswith("avg10="):
            avg10 = _avg_centi(String(words[i][byte = 6 : words[i].byte_length()]))
        elif words[i].startswith("avg60="):
            avg60 = _avg_centi(String(words[i][byte = 6 : words[i].byte_length()]))
        elif words[i].startswith("avg300="):
            avg300 = _avg_centi(
                String(words[i][byte = 7 : words[i].byte_length()])
            )
        elif words[i].startswith("total="):
            total = _parse_u64(String(words[i][byte = 6 : words[i].byte_length()]))
    if not avg10 or not avg60 or not avg300 or not total:
        return None
    return PressureLine(
        avg10.value(), avg60.value(), avg300.value(), total.value()
    )


def parse_pressure(text: String) -> Pressure:
    """The `some` and `full` lines of a pressure file
    (`some avg10=0.12 avg60=0.40 avg300=0.10 total=4120`). The first line of
    each kind counts; a line that does not parse is `None`."""
    var some: Optional[PressureLine] = None
    var full: Optional[PressureLine] = None
    var seen_some = False
    var seen_full = False
    var lines = _lines(text)
    for i in range(len(lines)):
        var words = _fields(lines[i])
        if len(words) == 0:
            continue
        if words[0] == "some" and not seen_some:
            seen_some = True
            some = _pressure_line(words)
        elif words[0] == "full" and not seen_full:
            seen_full = True
            full = _pressure_line(words)
    return Pressure(some^, full^)
