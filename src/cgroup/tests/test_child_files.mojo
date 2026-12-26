# =============================================================================
# test_child_files.mojo: the files written for a child, on a scratch tree
# =============================================================================
#
# A scratch tree shaped like `/sys/fs/cgroup`, under $TEST_TMPDIR (never the
# host's cgroup mount): a mount with `cgroup.controllers`, a service cgroup
# that is the process's own (a scratch `/proc/self/cgroup` names it), and its
# children. A child is made, each limit is written, and the file holds the
# exact text the kernel takes. The reads give back plain values from the
# files the kernel would hold. `remove` takes the deepest cgroup first and
# treats a missing one as removed. The failures: a child that exists, a
# write into a cgroup that is gone, a weight out of range, a read of a
# missing file, a file whose text is wrong, and a removal blocked by a file.
# =============================================================================

from std.os import listdir, makedirs, mkdir
from std.os.path import exists
from std.testing import TestSuite, assert_equal, assert_false, assert_true

from runtime_paths import test_tmpdir

from cgroup import (
    Cgroup,
    CgroupError,
    CgroupErrorKind,
    Controller,
    CpuMax,
)


def _write(path: String, text: String) raises:
    with open(path, "w") as f:
        f.write(text)


def _read(path: String) raises -> String:
    with open(path, "r") as f:
        return f.read()


def _service(name: String) raises -> Cgroup:
    """A scratch mount for one test, shaped like `/sys/fs/cgroup`, with the
    service cgroup `/system.slice/agent.service` the process is in; returns
    that cgroup, found as `Cgroup.own` finds it."""
    var root = test_tmpdir() + "/tree_" + name
    var mount = root + "/sys/fs/cgroup"
    makedirs(mount + "/system.slice/agent.service", exist_ok=True)
    _write(mount + "/cgroup.controllers", "cpuset cpu io memory hugetlb pids rdma misc\n")
    _write(
        mount + "/system.slice/agent.service/cgroup.controllers",
        "cpuset cpu io memory pids\n",
    )
    _write(mount + "/system.slice/agent.service/cgroup.subtree_control", "\n")
    _write(root + "/self_cgroup", "0::/system.slice/agent.service\n")
    return Cgroup.own(mount, root + "/self_cgroup")


def _make_error(cg: Cgroup, leaf: String) -> CgroupError:
    try:
        _ = cg.make_child(leaf)
    except e:
        return e.copy()
    return CgroupError(CgroupErrorKind.READ, "", "no error was raised")


def _remove_error(cg: Cgroup) -> CgroupError:
    try:
        cg.remove()
    except e:
        return e.copy()
    return CgroupError(CgroupErrorKind.READ, "", "no error was raised")


def _weight_error(cg: Cgroup, weight: UInt64) -> CgroupError:
    try:
        cg.write_cpu_weight(weight)
    except e:
        return e.copy()
    return CgroupError(CgroupErrorKind.READ, "", "no error was raised")


def _peak_error(cg: Cgroup) -> CgroupError:
    try:
        _ = cg.memory_peak()
    except e:
        return e.copy()
    return CgroupError(CgroupErrorKind.READ, "", "no error was raised")


def _cpu_max_error(cg: Cgroup) -> CgroupError:
    try:
        _ = cg.cpu_max()
    except e:
        return e.copy()
    return CgroupError(CgroupErrorKind.READ, "", "no error was raised")


def _events_error(cg: Cgroup) -> CgroupError:
    try:
        _ = cg.memory_events()
    except e:
        return e.copy()
    return CgroupError(CgroupErrorKind.READ, "", "no error was raised")


def _current_error(cg: Cgroup) -> CgroupError:
    try:
        _ = cg.memory_current()
    except e:
        return e.copy()
    return CgroupError(CgroupErrorKind.READ, "", "no error was raised")


def _kill_error(cg: Cgroup) -> CgroupError:
    try:
        cg.kill()
    except e:
        return e.copy()
    return CgroupError(CgroupErrorKind.READ, "", "no error was raised")


def test_controllers_are_listed_and_enabled_for_children() raises:
    var service = _service("controllers")
    var offered = service.controllers()
    assert_equal(len(offered), 5)
    assert_equal(offered[0], "cpuset")
    assert_equal(offered[4], "pids")
    assert_equal(len(service.subtree_control()), 0, "nothing handed down yet")
    var three = List[Controller]()
    three.append(Controller.CPU)
    three.append(Controller.MEMORY)
    three.append(Controller.PIDS)
    service.enable_controllers(three)
    assert_equal(_read(service.dir() + "/cgroup.subtree_control"), "+cpu +memory +pids")
    var enabled = service.subtree_control()
    assert_equal(len(enabled), 3)
    assert_equal(enabled[0], "+cpu")
    var one = List[Controller]()
    one.append(Controller.CPUSET)
    service.enable_controllers(one)
    assert_equal(_read(service.dir() + "/cgroup.subtree_control"), "+cpuset")
    var root = Cgroup(service.dir() + "/../..", "/")
    assert_equal(len(root.controllers()), 8)


def test_the_files_written_for_a_child() raises:
    var service = _service("child")
    var lease = service.make_child("lease-7")
    assert_equal(lease.name(), "/system.slice/agent.service/lease-7")
    assert_true(exists(lease.dir()), "the directory is made")
    lease.write_memory_oom_group(True)
    lease.write_memory_max(UInt64(3758096384))
    lease.write_memory_high(None)
    lease.write_memory_low(UInt64(1048576))
    lease.write_memory_min(UInt64(268435456))
    lease.write_memory_swap_max(UInt64(0))
    lease.write_memory_zswap_writeback(False)
    lease.write_cpu_weight(UInt64(250))
    lease.write_cpu_max(CpuMax(UInt64(150000), 100000))
    lease.write_cpuset_cpus("0-3,8")
    lease.write_cpuset_mems("0")
    lease.kill()
    var d = lease.dir() + "/"
    assert_equal(_read(d + "memory.oom.group"), "1")
    assert_equal(_read(d + "memory.max"), "3758096384")
    assert_equal(_read(d + "memory.high"), "max")
    assert_equal(_read(d + "memory.low"), "1048576")
    assert_equal(_read(d + "memory.min"), "268435456")
    assert_equal(_read(d + "memory.swap.max"), "0")
    assert_equal(_read(d + "memory.zswap.writeback"), "0")
    assert_equal(_read(d + "cpu.weight"), "250")
    assert_equal(_read(d + "cpu.max"), "150000 100000")
    assert_equal(_read(d + "cpuset.cpus"), "0-3,8")
    assert_equal(_read(d + "cpuset.mems"), "0")
    assert_equal(_read(d + "cgroup.kill"), "1")
    assert_equal(len(listdir(lease.dir())), 12, "no other file is written")
    # The other value of each switch, and no limit.
    lease.write_memory_oom_group(False)
    lease.write_memory_zswap_writeback(True)
    lease.write_memory_max(None)
    lease.write_memory_swap_max(None)
    lease.write_memory_high(UInt64(1))
    lease.write_cpu_max(CpuMax(None, 100000))
    lease.write_cpu_weight(UInt64(1))
    assert_equal(_read(d + "memory.oom.group"), "0")
    assert_equal(_read(d + "memory.zswap.writeback"), "1")
    assert_equal(_read(d + "memory.max"), "max")
    assert_equal(_read(d + "memory.swap.max"), "max")
    assert_equal(_read(d + "memory.high"), "1")
    assert_equal(_read(d + "cpu.max"), "max 100000")
    assert_equal(_read(d + "cpu.weight"), "1")
    lease.write_cpu_weight(UInt64(10000))
    assert_equal(_read(d + "cpu.weight"), "10000")


def test_a_weight_out_of_range_is_refused_before_any_write() raises:
    var service = _service("weight")
    var lease = service.make_child("w")
    var zero = _weight_error(lease, UInt64(0))
    assert_true(zero.kind == CgroupErrorKind.REFUSED, String(zero))
    assert_equal(
        String(zero),
        "refuse " + lease.dir() + "/cpu.weight: a weight is 1 to 10000, not 0",
    )
    var high = _weight_error(lease, UInt64(10001))
    assert_true(high.kind == CgroupErrorKind.REFUSED, String(high))
    assert_false(exists(lease.dir() + "/cpu.weight"), "nothing was written")


def test_making_a_child_that_exists_fails() raises:
    var service = _service("exists")
    _ = service.make_child("twice")
    var e = _make_error(service, "twice")
    assert_true(e.kind == CgroupErrorKind.MAKE, String(e))
    assert_equal(e.path, service.dir() + "/twice")
    var bad = _make_error(service, "../escape")
    assert_true(bad.kind == CgroupErrorKind.REFUSED, String(bad))
    assert_false(exists(service.dir() + "/../escape"), "nothing was made")


def test_a_write_into_a_cgroup_that_is_gone_fails() raises:
    var service = _service("gone")
    var gone = service.child("never-made")
    var e = _kill_error(gone)
    assert_true(e.kind == CgroupErrorKind.WRITE, String(e))
    assert_equal(e.path, gone.dir() + "/cgroup.kill")
    assert_equal(e.detail, "no such cgroup")
    assert_false(exists(gone.dir()), "the write made no cgroup")
    # A file the cgroup's directory holds but `open` cannot write.
    var lease = service.make_child("lease")
    mkdir(lease.dir() + "/cgroup.kill")
    var blocked = _kill_error(lease)
    assert_true(blocked.kind == CgroupErrorKind.WRITE, String(blocked))
    assert_equal(blocked.path, lease.dir() + "/cgroup.kill")


def test_the_root_cgroup_is_never_removed() raises:
    var service = _service("root")
    var mount = test_tmpdir() + "/tree_root/sys/fs/cgroup"
    for name in [String("/"), String("")]:
        var root = Cgroup(mount.copy(), name)
        var e = _remove_error(root)
        assert_true(e.kind == CgroupErrorKind.REFUSED, String(e))
        assert_equal(e.path, mount)
        assert_equal(e.detail, "the root cgroup is not removed")
    assert_true(exists(service.dir()), "nothing below the root was removed")


def test_reads_give_plain_values() raises:
    var service = _service("reads")
    var lease = service.make_child("r")
    var d = lease.dir() + "/"
    _write(d + "memory.current", "1056768\n")
    _write(d + "memory.peak", "3758096384\n")
    _write(d + "memory.max", "max\n")
    _write(d + "cpu.max", "max 100000\n")
    _write(d + "memory.events", "low 0\nhigh 0\nmax 4\noom 1\noom_kill 2\noom_group_kill 1\n")
    _write(d + "cpu.stat", "usage_usec 900\nuser_usec 600\nsystem_usec 300\n")
    _write(d + "cpu.pressure", "some avg10=0.50 avg60=0.25 avg300=0.10 total=81\n")
    _write(
        d + "memory.pressure",
        "some avg10=0.00 avg60=0.00 avg300=0.00 total=5\n"
        + "full avg10=0.00 avg60=0.00 avg300=0.00 total=2\n",
    )
    _write(
        d + "io.pressure",
        "some avg10=2.00 avg60=1.00 avg300=0.00 total=77\n"
        + "full avg10=1.00 avg60=0.00 avg300=0.00 total=33\n",
    )
    assert_equal(lease.memory_current(), UInt64(1056768))
    assert_equal(lease.memory_peak(), UInt64(3758096384))
    assert_false(Bool(lease.memory_max()), "max is no limit")
    assert_false(Bool(lease.cpu_max().quota_us), "max is no quota")
    assert_equal(lease.cpu_max().period_us, UInt64(100000))
    var events = lease.memory_events()
    assert_equal(events.max, UInt64(4))
    assert_equal(events.oom_kill, UInt64(2))
    assert_equal(lease.cpu_stat().usage_usec.value(), UInt64(900))
    assert_equal(lease.cpu_pressure().some.value().avg10_centi, UInt32(50))
    assert_false(Bool(lease.cpu_pressure().full))
    assert_equal(lease.memory_pressure().full.value().total_usec, UInt64(2))
    assert_equal(lease.io_pressure().some.value().total_usec, UInt64(77))
    assert_equal(lease.io_pressure().full.value().avg10_centi, UInt32(100))
    _write(d + "memory.max", "536870912\n")
    _write(d + "cpu.max", "50000 100000\n")
    assert_equal(lease.memory_max().value(), UInt64(536870912))
    assert_equal(lease.cpu_max().quota_us.value(), UInt64(50000))


def test_reads_name_a_missing_file_or_a_wrong_text() raises:
    var service = _service("badreads")
    var lease = service.make_child("b")
    var d = lease.dir() + "/"
    var missing = _peak_error(lease)
    assert_true(missing.kind == CgroupErrorKind.READ, String(missing))
    assert_equal(missing.path, d + "memory.peak")
    # A name the directory holds that cannot be read as a file.
    mkdir(d + "memory.current")
    var unreadable = _current_error(lease)
    assert_true(unreadable.kind == CgroupErrorKind.READ, String(unreadable))
    assert_equal(unreadable.path, d + "memory.current")
    _write(d + "memory.peak", "lots\n")
    var wrong = _peak_error(lease)
    assert_true(wrong.kind == CgroupErrorKind.PARSE, String(wrong))
    assert_equal(String(wrong), "parse " + d + "memory.peak: not a number: 'lots\n'")
    _write(d + "cpu.max", "150000\n")
    var cpu = _cpu_max_error(lease)
    assert_true(cpu.kind == CgroupErrorKind.PARSE, String(cpu))
    assert_equal(
        String(cpu),
        "parse " + d + "cpu.max: not '<quota> <period>' or 'max <period>': '150000\n'",
    )
    assert_true(_cpu_max_error(service).kind == CgroupErrorKind.READ)
    _write(d + "memory.events", "low 0\n")
    var events = _events_error(lease)
    assert_equal(String(events), "parse " + d + "memory.events: no high count")


def test_remove_takes_the_deepest_cgroup_first() raises:
    var service = _service("remove")
    var lease = service.make_child("lease")
    var vmm = lease.make_child("vmm")
    _ = vmm.make_child("inner")
    _ = lease.make_child("container")
    lease.remove()
    assert_false(exists(lease.dir()), "the lease and every cgroup below it are gone")
    assert_true(exists(service.dir()), "its parent stays")
    # Removing it again finds nothing to do.
    lease.remove()
    service.child("never-made").remove()


def test_remove_fails_on_what_rmdir_cannot_remove() raises:
    var service = _service("blocked")
    var lease = service.make_child("lease")
    var inner = lease.make_child("inner")
    # A cgroup's control files cannot be unlinked; on the scratch tree a
    # plain file stands for a cgroup that still holds a process.
    _write(inner.dir() + "/cgroup.procs", "4242\n")
    var e = _remove_error(lease)
    assert_true(e.kind == CgroupErrorKind.REMOVE, String(e))
    assert_equal(e.path, inner.dir(), "the deepest cgroup that stays is named")
    assert_true(exists(lease.dir()))
    # A plain file where a cgroup is named cannot be listed as one.
    _write(service.dir() + "/not-a-cgroup", "")
    var file = _remove_error(service.child("not-a-cgroup"))
    assert_true(file.kind == CgroupErrorKind.REMOVE, String(file))
    assert_equal(file.path, service.dir() + "/not-a-cgroup")


def main() raises:
    TestSuite.discover_tests[__functions_in_module()]().run()
