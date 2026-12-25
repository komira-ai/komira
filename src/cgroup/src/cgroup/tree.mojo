# =============================================================================
# tree.mojo: a cgroup v2 directory, its files and its children
# =============================================================================
#
# A `Cgroup` is a mount (`/sys/fs/cgroup` on a host, any directory in a test)
# and a name under it (`/` for the root, `/system.slice/x.service` below it),
# as `/proc/self/cgroup` names it. Nothing is touched when one is made: each
# method reads or writes the files of that one directory.
#
# - Find: `Cgroup.own` (the process's own cgroup), `parent`, `child`.
# - Shape the tree: `make_child`, `remove` (deepest first), `controllers`,
#   `subtree_control`, `enable_controllers`.
# - Write a limit: `write_cpu_max`, `write_cpu_weight`, `write_cpuset_cpus`,
#   `write_cpuset_mems`, `write_memory_oom_group`, `write_memory_max`,
#   `write_memory_high`, `write_memory_low`, `write_memory_min`,
#   `write_memory_swap_max`, `write_memory_zswap_writeback`; end it all with
#   `kill` (`cgroup.kill`).
# - Read what it used: `memory_current`, `memory_peak`, `memory_events`,
#   `cpu_stat`, `cpu_pressure`, `memory_pressure`, `io_pressure`, and the
#   limits `cpu_max` and `memory_max`.
#
# Every file call is the standard library's (`open`, `mkdir`, `rmdir`,
# `listdir`): the package makes no foreign call of its own and owns no
# pointer. A write is the whole value in one `write`, as the kernel takes a
# cgroup file; the kernel refuses a value it does not accept, and that
# refusal is the `CgroupError` (`WRITE`) the call raises.
# =============================================================================

from std.os import listdir, mkdir, rmdir
from std.os.path import exists, isdir

from cgroup.error import CgroupError, CgroupErrorKind
from cgroup.parse import (
    CpuMax,
    CpuStat,
    MemoryEvents,
    Pressure,
    _fields,
    _without_newline,
    format_cpu_max,
    format_limit,
    own_cgroup_of,
    parent_of,
    parse_count,
    parse_cpu_max,
    parse_cpu_stat,
    parse_limit,
    parse_memory_events,
    parse_pressure,
)

# Where the kernel mounts the cgroup v2 hierarchy.
comptime CGROUP_MOUNT = "/sys/fs/cgroup"
# Where the kernel names the cgroup of the calling process.
comptime PROC_SELF_CGROUP = "/proc/self/cgroup"
# The highest `cpu.weight` the kernel takes; the lowest is 1, the default 100.
comptime CPU_WEIGHT_MAX = UInt64(10_000)


@fieldwise_init
struct Controller(Equatable, ImplicitlyCopyable, Writable):
    """A cgroup v2 controller that `enable_controllers` hands to a cgroup's
    children. It writes as the kernel names it (`cpu`, `memory`)."""

    var _id: Int32

    comptime CPU = Controller(0)
    comptime CPUSET = Controller(1)
    comptime IO = Controller(2)
    comptime MEMORY = Controller(3)
    comptime PIDS = Controller(4)

    def __eq__(self, other: Self) -> Bool:
        return self._id == other._id

    def write_to(self, mut writer: Some[Writer]):
        if self._id == 0:
            writer.write("cpu")
        elif self._id == 1:
            writer.write("cpuset")
        elif self._id == 2:
            writer.write("io")
        elif self._id == 3:
            writer.write("memory")
        else:
            writer.write("pids")


def _read(path: String) raises CgroupError -> String:
    try:
        with open(path, "r") as f:
            return f.read()
    except e:
        raise CgroupError(CgroupErrorKind.READ, path.copy(), String(e))


def _write(dir: String, name: String, text: String) raises CgroupError:
    # A cgroup's files exist only while its directory does. The directory is
    # checked first so that a write into a cgroup that is gone fails here, on
    # every file system, rather than leaving it to how `open` treats a missing
    # directory: a directory made under the cgroup mount would be a new cgroup.
    var path = dir + "/" + name
    if not isdir(dir):
        raise CgroupError(CgroupErrorKind.WRITE, path.copy(), "no such cgroup")
    try:
        with open(path, "w") as f:
            f.write(text)
    except e:
        raise CgroupError(CgroupErrorKind.WRITE, path.copy(), String(e))


def _remove_tree(dir: String) raises CgroupError:
    """`rmdir` of every directory below `dir`, deepest first, then of `dir`;
    a `dir` that is not there is already removed."""
    var names: List[String]
    try:
        names = listdir(dir)
    except e:
        if exists(dir):
            raise CgroupError(CgroupErrorKind.REMOVE, dir.copy(), String(e))
        return
    for i in range(len(names)):
        var below = dir + "/" + names[i]
        if isdir(below):
            _remove_tree(below)
    try:
        rmdir(dir)
    except e:
        raise CgroupError(CgroupErrorKind.REMOVE, dir.copy(), String(e))


struct Cgroup(Copyable, Movable, Writable):
    """One cgroup: the directory `name` under the cgroup mount `mount`. It
    writes as its directory."""

    var _mount: String
    var _name: String

    def __init__(out self, var mount: String, var name: String):
        """The cgroup `name` (`/` for the root, `/a/b` below it) under the
        mount `mount`. Nothing is read or made."""
        self._mount = mount^
        self._name = name^

    @staticmethod
    def own(
        mount: String = CGROUP_MOUNT,
        proc_self_cgroup: String = PROC_SELF_CGROUP,
    ) raises CgroupError -> Cgroup:
        """The cgroup the calling process is in: the `0::` line of
        `proc_self_cgroup`, under `mount`.

        Raises:
            CgroupError: `READ` when `proc_self_cgroup` cannot be read;
                `PARSE` when it has no `0::` line (cgroup v1 alone).
        """
        var name = own_cgroup_of(_read(proc_self_cgroup))
        if not name:
            raise CgroupError(
                CgroupErrorKind.PARSE,
                proc_self_cgroup.copy(),
                'no cgroup v2 ("0::") line',
            )
        return Cgroup(mount.copy(), name.value().copy())

    def name(self) -> String:
        """The name, relative to the mount: `/` or `/a/b`."""
        return self._name.copy()

    def dir(self) -> String:
        """The directory: the mount, then the name (the mount alone for the
        root)."""
        if self._name == "/" or self._name == "":
            return self._mount.copy()
        return self._mount + self._name

    def write_to(self, mut writer: Some[Writer]):
        writer.write(self.dir())

    def _file(self, name: String) -> String:
        return self.dir() + "/" + name

    def parent(self) -> Optional[Cgroup]:
        """The cgroup above this one, or `None` for the root."""
        if self._name == "/" or self._name == "":
            return None
        return Cgroup(self._mount.copy(), parent_of(self._name))

    def child(self, leaf: String) raises CgroupError -> Cgroup:
        """The cgroup `leaf` directly below this one. Nothing is made.

        Raises:
            CgroupError: `REFUSED` for a leaf that is empty, `.` or `..`, or
                holds a `/` or a NUL byte: it would name another directory.
        """
        var bad = leaf == "" or leaf == "." or leaf == ".."
        for b in leaf.as_bytes():
            if Int(b) == 47 or Int(b) == 0:
                bad = True
        if bad:
            raise CgroupError(
                CgroupErrorKind.REFUSED,
                self.dir(),
                "not a cgroup name: '" + leaf + "'",
            )
        var base = self._name.copy()
        if base == "/" or base == "":
            base = String("")
        return Cgroup(self._mount.copy(), base + "/" + leaf)

    def make_child(self, leaf: String) raises CgroupError -> Cgroup:
        """Makes the cgroup `leaf` below this one and returns it. The kernel
        fills it with the files of the controllers this cgroup enables.

        Raises:
            CgroupError: `REFUSED` for a bad leaf (see `child`); `MAKE` when
                it exists or cannot be made.
        """
        var made = self.child(leaf)
        try:
            mkdir(made.dir())
        except e:
            raise CgroupError(CgroupErrorKind.MAKE, made.dir(), String(e))
        return made^

    def remove(self) raises CgroupError:
        """Removes this cgroup and every cgroup below it, deepest first. A
        cgroup that is not there is already removed. One pass: a cgroup that
        still holds a process fails with `REMOVE`; the caller decides
        whether to `kill` and try again. The root cgroup is never removed.

        Raises:
            CgroupError: `REMOVE`, naming the directory that could not be
                listed or removed; `REFUSED` for the root cgroup.
        """
        if self._name == "/" or self._name == "":
            raise CgroupError(
                CgroupErrorKind.REFUSED,
                self.dir(),
                "the root cgroup is not removed",
            )
        _remove_tree(self.dir())

    def controllers(self) raises CgroupError -> List[String]:
        """The controllers this cgroup may hand to its children
        (`cgroup.controllers`), as the kernel names them."""
        return _fields(_without_newline(_read(self._file("cgroup.controllers"))))

    def subtree_control(self) raises CgroupError -> List[String]:
        """The controllers this cgroup hands to its children
        (`cgroup.subtree_control`)."""
        return _fields(
            _without_newline(_read(self._file("cgroup.subtree_control")))
        )

    def enable_controllers(self, controllers: List[Controller]) raises CgroupError:
        """Hands `controllers` to this cgroup's children: writes
        `+<name>` for each, space-separated, to `cgroup.subtree_control`.
        The kernel refuses a controller this cgroup is not offered, and any
        controller while this cgroup holds a process (it allows processes
        only in a cgroup that hands no controller down)."""
        var text = String("")
        for i in range(len(controllers)):
            if i > 0:
                text += " "
            text += "+" + String(controllers[i])
        _write(self.dir(), "cgroup.subtree_control", text)

    def kill(self) raises CgroupError:
        """Kills every process in this cgroup and below it: writes `1` to
        `cgroup.kill`."""
        _write(self.dir(), "cgroup.kill", "1")

    def write_cpu_max(self, value: CpuMax) raises CgroupError:
        """Writes `cpu.max`: at most `quota_us` of CPU time in each
        `period_us` (`max` when there is no quota)."""
        _write(self.dir(), "cpu.max", format_cpu_max(value))

    def write_cpu_weight(self, weight: UInt64) raises CgroupError:
        """Writes `cpu.weight`, this cgroup's share of the CPU against its
        siblings when they all want it: 1 to 10000, the kernel's default is
        100.

        Raises:
            CgroupError: `REFUSED` for a weight outside 1 to 10000.
        """
        if weight < 1 or weight > CPU_WEIGHT_MAX:
            raise CgroupError(
                CgroupErrorKind.REFUSED,
                self._file("cpu.weight"),
                "a weight is 1 to 10000, not " + String(weight),
            )
        _write(self.dir(), "cpu.weight", String(weight))

    def write_cpuset_cpus(self, cpus: String) raises CgroupError:
        """Writes `cpuset.cpus`, the CPUs this cgroup may run on, as a list
        such as `0-3,8`."""
        _write(self.dir(), "cpuset.cpus", cpus)

    def write_cpuset_mems(self, mems: String) raises CgroupError:
        """Writes `cpuset.mems`, the memory nodes this cgroup may allocate
        from, as a list such as `0` or `0-1`."""
        _write(self.dir(), "cpuset.mems", mems)

    def write_memory_oom_group(self, whole: Bool) raises CgroupError:
        """Writes `memory.oom.group`: with `whole`, an OOM kill of one
        process here kills every process of this cgroup."""
        _write(self.dir(), "memory.oom.group", "1" if whole else "0")

    def write_memory_max(self, limit: Optional[UInt64]) raises CgroupError:
        """Writes `memory.max`, the hard limit in bytes (`max` for `None`)."""
        _write(self.dir(), "memory.max", format_limit(limit))

    def write_memory_high(self, limit: Optional[UInt64]) raises CgroupError:
        """Writes `memory.high`, the throttle limit in bytes (`max` for
        `None`)."""
        _write(self.dir(), "memory.high", format_limit(limit))

    def write_memory_low(self, bytes: UInt64) raises CgroupError:
        """Writes `memory.low`, the memory reclaimed from this cgroup only
        when nothing else can be."""
        _write(self.dir(), "memory.low", String(bytes))

    def write_memory_min(self, bytes: UInt64) raises CgroupError:
        """Writes `memory.min`, the memory never reclaimed from this cgroup."""
        _write(self.dir(), "memory.min", String(bytes))

    def write_memory_swap_max(self, limit: Optional[UInt64]) raises CgroupError:
        """Writes `memory.swap.max`, the swap limit in bytes (`max` for
        `None`)."""
        _write(self.dir(), "memory.swap.max", format_limit(limit))

    def write_memory_zswap_writeback(self, on: Bool) raises CgroupError:
        """Writes `memory.zswap.writeback`: without `on`, pages of this
        cgroup in zswap are never written to the swap device."""
        _write(self.dir(), "memory.zswap.writeback", "1" if on else "0")

    def cpu_max(self) raises CgroupError -> CpuMax:
        """Reads `cpu.max`.

        Raises:
            CgroupError: `READ`, or `PARSE` when the text is not
                `<quota> <period>` or `max <period>`.
        """
        var path = self._file("cpu.max")
        var text = _read(path)
        var value = parse_cpu_max(text)
        if not value:
            raise CgroupError(
                CgroupErrorKind.PARSE,
                path^,
                "not '<quota> <period>' or 'max <period>': '" + text + "'",
            )
        return value.value().copy()

    def memory_max(self) raises CgroupError -> Optional[UInt64]:
        """Reads `memory.max`: the hard limit in bytes, `None` for `max`."""
        var path = self._file("memory.max")
        return parse_limit(_read(path), path)

    def memory_current(self) raises CgroupError -> UInt64:
        """Reads `memory.current`: the memory this cgroup holds now, in
        bytes."""
        var path = self._file("memory.current")
        return parse_count(_read(path), path)

    def memory_peak(self) raises CgroupError -> UInt64:
        """Reads `memory.peak`: the most memory this cgroup has held at once,
        in bytes."""
        var path = self._file("memory.peak")
        return parse_count(_read(path), path)

    def memory_events(self) raises CgroupError -> MemoryEvents:
        """Reads `memory.events` (`parse_memory_events`)."""
        var path = self._file("memory.events")
        return parse_memory_events(_read(path), path)

    def cpu_stat(self) raises CgroupError -> CpuStat:
        """Reads `cpu.stat` (`parse_cpu_stat`)."""
        return parse_cpu_stat(_read(self._file("cpu.stat")))

    def cpu_pressure(self) raises CgroupError -> Pressure:
        """Reads `cpu.pressure` (`parse_pressure`)."""
        return parse_pressure(_read(self._file("cpu.pressure")))

    def memory_pressure(self) raises CgroupError -> Pressure:
        """Reads `memory.pressure` (`parse_pressure`)."""
        return parse_pressure(_read(self._file("memory.pressure")))

    def io_pressure(self) raises CgroupError -> Pressure:
        """Reads `io.pressure` (`parse_pressure`)."""
        return parse_pressure(_read(self._file("io.pressure")))
