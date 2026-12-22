# =============================================================================
# cpu_max — the cgroup v2 `cpu.max` file as a whole-CPU cap
# =============================================================================
#
# `cpu.max` holds "<quota> <period>" in microseconds, or "max <period>" when
# the cgroup has no quota. The cap is ceil(quota / period): a cgroup allowed
# 1.5 CPUs of time gets 2 threads, never 1. Pure: the caller reads the file
# (`cpu_topology._read_cgroup_v2_quota_cores`), so every shape of the text is
# checked from literals.
# =============================================================================

comptime _ASCII_ZERO: Int = 48  # '0'
comptime _ASCII_NINE: Int = 57  # '9'
comptime _ASCII_NEWLINE: Int = 10  # '\n'
comptime _ASCII_SPACE: Int = 32  # ' '


def cpu_max_quota_cores(contents: String) -> Int:
    """The whole-CPU cap the cgroup v2 `cpu.max` text `contents` sets.

    Args:
        contents: The text of a `cpu.max` file: "<quota> <period>" in
            microseconds, or "max <period>".

    Returns:
        ceil(quota / period), at least 1, or 0 when the text sets no cap: the
        quota is "max", the file is empty or missing, or either number is
        absent, zero or not a number.
    """
    var n = contents.byte_length()
    if n == 0:
        return 0
    var bs = contents.as_bytes()
    # A first byte that is not a digit: "max" (unlimited) or not a number.
    var first = Int(bs[0])
    if first < _ASCII_ZERO or first > _ASCII_NINE:
        return 0
    var i = 0
    var quota = 0
    while i < n:
        var d = Int(bs[i])
        if d < _ASCII_ZERO or d > _ASCII_NINE:
            break
        quota = quota * 10 + (d - _ASCII_ZERO)
        i += 1
    while i < n and (
        Int(bs[i]) == _ASCII_SPACE or Int(bs[i]) == _ASCII_NEWLINE
    ):
        i += 1
    var period = 0
    while i < n:
        var d = Int(bs[i])
        if d < _ASCII_ZERO or d > _ASCII_NINE:
            break
        period = period * 10 + (d - _ASCII_ZERO)
        i += 1
    if quota <= 0 or period <= 0:
        return 0
    # quota >= 1 and period >= 1, so the ceiling is at least 1.
    return (quota + period - 1) // period
