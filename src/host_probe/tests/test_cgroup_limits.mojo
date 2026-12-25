# =============================================================================
# test_cgroup_limits.mojo — the cgroup v2 memory cap and CPU quota host_probe
# reads, on a scratch tree shaped like `/sys/fs/cgroup`.
# =============================================================================
#
# Both readers find the process's cgroup in a `/proc/self/cgroup` and read
# under a mount, here a fresh temporary directory, never the host's. The
# memory cap is the first number of bytes in `memory.max` from the leaf up,
# reading at most 12 cgroups; `max`, a missing file and a file that is no
# number go one level up. The CPU quota is the leaf's `cpu.max` alone, as
# whole CPUs rounded up. A missing proc file, or one with no cgroup v2 line,
# gives 0 (no cap) for both.
# =============================================================================

from std.os import makedirs
from std.tempfile import mkdtemp
from std.testing import TestSuite, assert_equal

from host_probe.cpu_topology import _cgroup_v2_quota_cores_at
from host_probe.proc_probe import _cgroup_v2_mem_max_bytes_at


def _write(path: String, text: String) raises:
    with open(path, "w") as f:
        f.write_bytes(text.as_bytes())


def _tree(own: String) raises -> String:
    """A fresh scratch root holding `mnt/` (the mount, with the directories
    of `own` and its ancestors) and `self_cgroup` naming `own`."""
    var root = mkdtemp(prefix="komira_host_cg_")
    makedirs(root + "/mnt" + own, exist_ok=True)
    _write(root + "/self_cgroup", "0::" + own + "\n")
    return root^


def test_memory_cap_is_the_first_number_from_the_leaf_up() raises:
    var root = _tree("/system.slice/agent.service")
    var mnt = root + "/mnt"
    var proc = root + "/self_cgroup"
    _write(mnt + "/system.slice/agent.service/memory.max", "max\n")
    _write(mnt + "/system.slice/memory.max", "17179869184\n")
    assert_equal(_cgroup_v2_mem_max_bytes_at(mnt, proc), 17179869184, "the leaf says max")
    _write(mnt + "/system.slice/agent.service/memory.max", "536870912\n")
    assert_equal(
        _cgroup_v2_mem_max_bytes_at(mnt, proc),
        536870912,
        "the leaf's number, not its parent's",
    )
    _write(mnt + "/system.slice/agent.service/memory.max", "lots\n")
    assert_equal(
        _cgroup_v2_mem_max_bytes_at(mnt, proc), 17179869184, "no number: one level up"
    )
    _write(mnt + "/system.slice/agent.service/memory.max", "0\n")
    assert_equal(
        _cgroup_v2_mem_max_bytes_at(mnt, proc), 17179869184, "0 is no cap: one level up"
    )


def test_memory_cap_is_zero_with_no_number_anywhere() raises:
    var root = _tree("/a/b")
    var mnt = root + "/mnt"
    var proc = root + "/self_cgroup"
    assert_equal(_cgroup_v2_mem_max_bytes_at(mnt, proc), 0, "no memory.max at all")
    _write(mnt + "/a/b/memory.max", "max\n")
    _write(mnt + "/a/memory.max", "max\n")
    assert_equal(_cgroup_v2_mem_max_bytes_at(mnt, proc), 0, "max all the way up")
    assert_equal(_cgroup_v2_mem_max_bytes_at(mnt, root + "/absent"), 0, "no proc file")
    _write(root + "/v1", "12:memory:/a/b\n")
    assert_equal(_cgroup_v2_mem_max_bytes_at(mnt, root + "/v1"), 0, "cgroup v1 alone")


def test_memory_cap_reads_at_most_twelve_cgroups() raises:
    # Twelve levels: the top one is the twelfth read, so its cap is found.
    var twelve = String("")
    for i in range(12):
        twelve += "/l" + String(i)
    var root = _tree(twelve)
    _write(root + "/mnt/l0/memory.max", "1073741824\n")
    assert_equal(_cgroup_v2_mem_max_bytes_at(root + "/mnt", root + "/self_cgroup"), 1073741824)
    # Thirteen: the top one would be the thirteenth read, which is not made.
    var deep = _tree(twelve + "/l12")
    _write(deep + "/mnt/l0/memory.max", "1073741824\n")
    assert_equal(_cgroup_v2_mem_max_bytes_at(deep + "/mnt", deep + "/self_cgroup"), 0)


def test_cpu_quota_is_the_leafs_alone_in_whole_cpus() raises:
    var root = _tree("/system.slice/agent.service")
    var mnt = root + "/mnt"
    var proc = root + "/self_cgroup"
    assert_equal(_cgroup_v2_quota_cores_at(mnt, proc), 0, "no cpu.max")
    _write(mnt + "/system.slice/agent.service/cpu.max", "150000 100000\n")
    assert_equal(_cgroup_v2_quota_cores_at(mnt, proc), 2, "1.5 CPUs round up to 2")
    _write(mnt + "/system.slice/agent.service/cpu.max", "max 100000\n")
    _write(mnt + "/system.slice/cpu.max", "100000 100000\n")
    assert_equal(_cgroup_v2_quota_cores_at(mnt, proc), 0, "a parent's quota is not read")
    _write(mnt + "/system.slice/agent.service/cpu.max", "150000\n")
    assert_equal(_cgroup_v2_quota_cores_at(mnt, proc), 0, "not the kernel's shape")
    assert_equal(_cgroup_v2_quota_cores_at(mnt, root + "/absent"), 0, "no proc file")
    _write(root + "/v1", "4:cpu,cpuacct:/x\n")
    assert_equal(_cgroup_v2_quota_cores_at(mnt, root + "/v1"), 0, "cgroup v1 alone")


def main() raises:
    TestSuite.discover_tests[__functions_in_module()]().run()
