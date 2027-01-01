# =============================================================================
# test_own_cgroup.mojo: the own cgroup, names, parents, children, error text
# =============================================================================
#
# `own_cgroup_of` and `parent_of` are pure and checked from literals,
# including names with bytes above 0x7f. `Cgroup.own` reads a scratch
# `/proc/self/cgroup` under $TEST_TMPDIR, never the host's. `child` refuses a
# leaf that would name another directory before anything is touched. The
# words a `Controller` and a `CgroupErrorKind` write are the kernel's and the
# package's, by exact text.
# =============================================================================

from std.os import makedirs
from std.testing import TestSuite, assert_equal, assert_false, assert_true

from runtime_paths import test_tmpdir

from cgroup import (
    CGROUP_MOUNT,
    Cgroup,
    CgroupError,
    CgroupErrorKind,
    Controller,
    PROC_SELF_CGROUP,
    own_cgroup_of,
    parent_of,
)


def _scratch(name: String) raises -> String:
    """A new directory of this test's own under the run's private scratch
    directory."""
    var path = test_tmpdir() + "/own_" + name
    makedirs(path, exist_ok=True)
    return path^


def _write(path: String, text: String) raises:
    with open(path, "w") as f:
        f.write(text)


def _shown(value: Optional[String]) -> String:
    if value:
        return "Some(" + value.value() + ")"
    return "None"


def _own_error(mount: String, proc: String) -> CgroupError:
    try:
        _ = Cgroup.own(mount, proc)
    except e:
        return e.copy()
    return CgroupError(CgroupErrorKind.READ, "", "no error was raised")


def _child_error(cg: Cgroup, leaf: String) -> CgroupError:
    try:
        _ = cg.child(leaf)
    except e:
        return e.copy()
    return CgroupError(CgroupErrorKind.READ, "", "no error was raised")


def test_own_cgroup_is_the_unified_line() raises:
    assert_equal(_shown(own_cgroup_of("")), "None")
    assert_equal(_shown(own_cgroup_of("1:cpu:/x\n")), "None", "no 0:: line")
    assert_equal(_shown(own_cgroup_of("0::/a/b\n")), "Some(/a/b)")
    assert_equal(_shown(own_cgroup_of("0::/a/b")), "Some(/a/b)", "no newline")
    assert_equal(_shown(own_cgroup_of("0::/a\r\n")), "Some(/a)", "stops at CR")
    assert_equal(_shown(own_cgroup_of("0::/\n")), "Some(/)", "the root")
    assert_equal(
        _shown(own_cgroup_of("1:cpu:/x\n0::/user.slice/s.scope\n")),
        "Some(/user.slice/s.scope)",
        "a hybrid file",
    )
    assert_equal(
        _shown(own_cgroup_of("10::/x\n0::/y\n")),
        "Some(/y)",
        "0:: counts only at the start of a line",
    )
    assert_equal(
        _shown(own_cgroup_of("0::/first\n0::/second\n")),
        "Some(/first)",
        "the first 0:: line",
    )


def test_own_cgroup_keeps_bytes_above_0x7f() raises:
    # "/é" is 3 bytes (é is C3 A9); a copy by code point per byte would be 5.
    var got = own_cgroup_of("0::/é\n")
    assert_true(Bool(got))
    assert_equal(got.value().byte_length(), 3, "one byte out per byte in")
    assert_equal(got.value(), "/é")


def test_parent_of_strips_the_last_part() raises:
    assert_equal(parent_of(""), "/")
    assert_equal(parent_of("/"), "/")
    assert_equal(parent_of("/a"), "/")
    assert_equal(parent_of("/a/b"), "/a")
    assert_equal(parent_of("/user.slice/u.slice/s.scope"), "/user.slice/u.slice")
    # No slash after the first byte: straight to the root.
    assert_equal(parent_of("ab"), "/")
    # "/a/é" is 5 bytes (é is C3 A9).
    var parent = parent_of("/a/é/b")
    assert_equal(parent.byte_length(), 5, "one byte out per byte in")
    assert_equal(parent, "/a/é")


def test_own_reads_the_proc_file_it_is_given() raises:
    var root = _scratch("reads")
    var proc = root + "/cgroup"
    _write(proc, "0::/system.slice/agent.service\n")
    var own = Cgroup.own(root + "/mnt", proc)
    assert_equal(own.name(), "/system.slice/agent.service")
    assert_equal(own.dir(), root + "/mnt/system.slice/agent.service")
    assert_equal(String(own), own.dir(), "a cgroup writes as its directory")


def test_own_refuses_cgroup_v1_and_a_missing_file() raises:
    var root = _scratch("refuses")
    var proc = root + "/cgroup"
    _write(proc, "12:cpu,cpuacct:/x\n1:name=systemd:/x\n")
    var v1 = _own_error(root, proc)
    assert_true(v1.kind == CgroupErrorKind.PARSE, String(v1))
    assert_equal(String(v1), "parse " + proc + ': no cgroup v2 ("0::") line')
    var missing = _own_error(root, root + "/absent")
    assert_true(missing.kind == CgroupErrorKind.READ, String(missing))
    assert_equal(missing.path, root + "/absent")


def test_the_defaults_name_the_kernel_paths() raises:
    assert_equal(String(CGROUP_MOUNT), "/sys/fs/cgroup")
    assert_equal(String(PROC_SELF_CGROUP), "/proc/self/cgroup")


def test_root_has_no_parent_and_children_join_under_it() raises:
    var root = Cgroup("/m", "/")
    assert_equal(root.dir(), "/m")
    assert_false(Bool(root.parent()), "the root has no parent")
    var empty = Cgroup("/m", "")
    assert_equal(empty.dir(), "/m", "an empty name is the root")
    assert_false(Bool(empty.parent()))
    var a = root.child("a")
    assert_equal(a.name(), "/a")
    assert_equal(a.dir(), "/m/a")
    var b = a.child("b.scope")
    assert_equal(b.name(), "/a/b.scope")
    assert_equal(b.parent().value().name(), "/a")
    assert_equal(a.parent().value().name(), "/")
    assert_equal(empty.child("c").name(), "/c")


def test_child_refuses_a_name_that_leaves_the_cgroup() raises:
    var cg = Cgroup("/m", "/a")
    var bad = List[String]()
    bad.append("")
    bad.append(".")
    bad.append("..")
    bad.append("x/y")
    bad.append("/x")
    bad.append("x" + chr(0) + "y")
    for i in range(len(bad)):
        var e = _child_error(cg, bad[i])
        assert_true(e.kind == CgroupErrorKind.REFUSED, String(e))
        assert_equal(
            String(e), "refuse /m/a: not a cgroup name: '" + bad[i] + "'"
        )
    # A dot inside a name is a name.
    assert_equal(cg.child("..x").name(), "/a/..x")
    assert_equal(cg.child("x.").name(), "/a/x.")


def test_controllers_and_error_kinds_write_their_names() raises:
    assert_equal(String(Controller.CPU), "cpu")
    assert_equal(String(Controller.CPUSET), "cpuset")
    assert_equal(String(Controller.IO), "io")
    assert_equal(String(Controller.MEMORY), "memory")
    assert_equal(String(Controller.PIDS), "pids")
    assert_true(Controller.CPU == Controller.CPU)
    assert_false(Controller.CPU == Controller.MEMORY)
    assert_equal(String(CgroupErrorKind.READ), "read")
    assert_equal(String(CgroupErrorKind.WRITE), "write")
    assert_equal(String(CgroupErrorKind.MAKE), "make")
    assert_equal(String(CgroupErrorKind.REMOVE), "remove")
    assert_equal(String(CgroupErrorKind.PARSE), "parse")
    assert_equal(String(CgroupErrorKind.REFUSED), "refuse")
    assert_false(CgroupErrorKind.READ == CgroupErrorKind.WRITE)
    var e = CgroupError(CgroupErrorKind.WRITE, "/m/a/cpu.max", "Invalid argument")
    assert_equal(String(e), "write /m/a/cpu.max: Invalid argument")


def main() raises:
    TestSuite.discover_tests[__functions_in_module()]().run()
