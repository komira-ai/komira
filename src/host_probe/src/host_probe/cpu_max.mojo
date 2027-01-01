# =============================================================================
# cpu_max — the cgroup v2 `cpu.max` file as a whole-CPU cap
# =============================================================================
#
# `cpu.max` holds "<quota> <period>" in microseconds, or "max <period>" when
# the cgroup has no quota. The cap is ceil(quota / period): a cgroup allowed
# 1.5 CPUs of time gets 2 threads, never 1. Pure: the text is read by the
# `cgroup` package (`cgroup.parse_cpu_max`, which takes exactly the shapes the
# kernel writes), and the file by `cpu_topology._read_cgroup_v2_quota_cores`
# through `cgroup.Cgroup.cpu_max`, so every shape of the text is checked from
# literals.
# =============================================================================

from cgroup import CpuMax, parse_cpu_max


def cpu_max_quota_cores(contents: String) -> Int:
    """The whole-CPU cap the cgroup v2 `cpu.max` text `contents` sets.

    Args:
        contents: The text of a `cpu.max` file: "<quota> <period>" in
            microseconds, or "max <period>".

    Returns:
        ceil(quota / period), at least 1, or 0 when the text sets no cap: the
        quota is "max", the file is empty or missing, or the text is not the
        shape the kernel writes (a number missing, zero in the period, or not
        a number).
    """
    var value = parse_cpu_max(contents)
    if not value:
        return 0
    return _quota_cores(value.value())


def _quota_cores(value: CpuMax) -> Int:
    """ceil(quota / period) of a read `cpu.max`; 0 for no quota or a zero
    quota. The period is never 0 (`parse_cpu_max` refuses it)."""
    if not value.quota_us:
        return 0
    var quota = value.quota_us.value()
    var cores = quota // value.period_us
    if quota % value.period_us != 0:
        cores += 1
    return Int(min(cores, UInt64(Int.MAX)))
