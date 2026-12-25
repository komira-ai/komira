# =============================================================================
# test_cgroup_integration.mojo: the package against the host's real cgroup v2
# =============================================================================
#
# The named target `cgroup_integration`, run on the farm, never in the pull
# request check: it reads `/proc/self/cgroup` and `/sys/fs/cgroup`, and it
# makes a child of the process's own cgroup when the process may.
#
# - The own cgroup is the `0::` line of `/proc/self/cgroup`, and its
#   directory exists under the mount.
# - The kernel's own files parse: `cgroup.controllers`, `cpu.stat`,
#   `memory.current`, `memory.events`, `cpu.max`, `memory.max` and the
#   pressure files, each where the kernel writes it.
# - A child made below the own cgroup (when its user may write there): the
#   kernel takes a `cpu.weight` and gives it back, refuses a `cpuset.cpus`
#   that is not a list (`WRITE`), and the child is removed.
#
# A case the host cannot run (no cgroup v2, a controller not enabled, a
# cgroup the user may not write) is skipped with the reason printed.
# =============================================================================

from std.os import getenv
from std.os.path import exists
from std.testing import TestSuite, assert_equal, assert_false, assert_true

from cgroup import Cgroup, CgroupErrorKind, own_cgroup_of


def _read(path: String) raises -> String:
    with open(path, "r") as f:
        return f.read()


def _own() raises -> Cgroup:
    return Cgroup.own()


def _child_name() -> String:
    """A child name of this run's own: the runner's private directory makes
    two runs on one host differ."""
    var tag = getenv("TEST_TMPDIR", "run")
    var name = String("komira-cgroup-test-")
    for b in tag.as_bytes():
        var c = Int(b)
        if (c >= 48 and c <= 57) or (c >= 97 and c <= 122):
            name += chr(c)
    return name^


def test_own_cgroup_is_the_unified_line_of_proc() raises:
    var own = _own()
    var line = own_cgroup_of(_read("/proc/self/cgroup"))
    assert_equal(own.name(), line.value())
    assert_true(exists(own.dir()), "the own cgroup's directory exists")


def test_the_kernels_files_parse() raises:
    var own = _own()
    var d = own.dir() + "/"
    var offered = own.controllers()
    var stat = own.cpu_stat()
    assert_true(Bool(stat.usage_usec), "cpu.stat always counts usage_usec")
    assert_true(Bool(stat.user_usec))
    assert_true(Bool(stat.system_usec))
    if exists(d + "memory.current"):
        _ = own.memory_current()
        # memory.events parses only with every counter the kernel writes.
        _ = own.memory_events()
        _ = own.memory_max()
    if exists(d + "cpu.max"):
        assert_true(own.cpu_max().period_us > UInt64(0))
    if exists(d + "cpu.pressure"):
        assert_true(Bool(own.cpu_pressure().some), "cpu.pressure has a some line")
    if exists(d + "memory.pressure"):
        var p = own.memory_pressure()
        assert_true(Bool(p.some))
        assert_true(Bool(p.full))
    if exists(d + "io.pressure"):
        assert_true(Bool(own.io_pressure().some))
    print("own cgroup", own.name(), "offers", len(offered), "controllers")


def _exercise(child: Cgroup) raises:
    """The writes the kernel takes and refuses, on a child it made."""
    if exists(child.dir() + "/cpu.weight"):
        child.write_cpu_weight(UInt64(250))
        assert_equal(_read(child.dir() + "/cpu.weight"), "250\n")
    if exists(child.dir() + "/cpuset.cpus"):
        var refused = False
        try:
            child.write_cpuset_cpus("not-a-list")
        except e:
            refused = e.kind == CgroupErrorKind.WRITE
        assert_true(refused, "the kernel refuses a cpuset that is no list")
    if exists(child.dir() + "/memory.oom.group"):
        child.write_memory_oom_group(True)
        assert_equal(_read(child.dir() + "/memory.oom.group"), "1\n")


def test_a_child_takes_a_weight_and_is_removed() raises:
    var own = _own()
    var child = own.make_child(_child_name())
    var failed = String("")
    try:
        _exercise(child)
    except e:
        failed = String(e)
    child.remove()
    assert_false(exists(child.dir()), "the child is removed")
    assert_equal(failed, "", "every write on the child")


def _may_make_children() -> String:
    """Why a child cannot be made below the own cgroup on this host, or
    empty when one can."""
    try:
        var own = Cgroup.own()
        var probe = own.make_child(_child_name() + "probe")
        probe.remove()
        return String("")
    except e:
        return String(e)


def main() raises:
    var suite = TestSuite()
    var why_not_v2 = String("")
    try:
        _ = Cgroup.own()
    except e:
        why_not_v2 = String(e)
    if why_not_v2 != "":
        print(
            "SKIP every case: this host has no cgroup v2 own cgroup ("
            + why_not_v2
            + ")"
        )
        suite.test[test_own_cgroup_is_the_unified_line_of_proc]()
        suite.skip[test_own_cgroup_is_the_unified_line_of_proc]()
        suite.test[test_the_kernels_files_parse]()
        suite.skip[test_the_kernels_files_parse]()
        suite.test[test_a_child_takes_a_weight_and_is_removed]()
        suite.skip[test_a_child_takes_a_weight_and_is_removed]()
        suite^.run()
        return
    suite.test[test_own_cgroup_is_the_unified_line_of_proc]()
    suite.test[test_the_kernels_files_parse]()
    var why_not_child = _may_make_children()
    if why_not_child != "":
        print(
            "SKIP test_a_child_takes_a_weight_and_is_removed: the own cgroup"
            + " takes no child here ("
            + why_not_child
            + ")"
        )
        suite.test[test_a_child_takes_a_weight_and_is_removed]()
        suite.skip[test_a_child_takes_a_weight_and_is_removed]()
    else:
        suite.test[test_a_child_takes_a_weight_and_is_removed]()
    suite^.run()
