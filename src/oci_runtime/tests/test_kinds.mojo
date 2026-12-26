# =============================================================================
# oci_runtime/tests/test_kinds.mojo — the names of the spec's vocabularies.
# =============================================================================
#
# Holds that every value of each vocabulary writes the name `oci-spec` 0.7
# writes for it (`network` and `mount`, not `net` and `mnt`; `SCMP_` and
# `RLIMIT_` names in capitals; device letters), that `parse` of a
# capability or a seccomp action, operator or architecture gives back the
# value of each of its names, and that a name such a vocabulary does not
# hold (another spelling, another case, empty) is refused `UNKNOWN_NAME`
# with the name in the message, and that each value of a vocabulary equals
# itself and no other value of it. Holds too that `Capability.every()` is every
# capability once, in name order, as a host container holds them, and the
# names `OciRuntimeErrorKind` writes.
# =============================================================================

from std.testing import TestSuite, assert_equal, assert_true

from oci_runtime import (
    Capability,
    DeviceKind,
    NamespaceKind,
    OciRuntimeError,
    OciRuntimeErrorKind,
    RlimitKind,
    SeccompAction,
    SeccompArch,
    SeccompOperator,
)


def test_namespace_types_write_their_spec_names() raises:
    var names: List[String] = [
        "pid", "network", "ipc", "uts", "user", "cgroup", "mount", "time",
    ]
    var kinds: List[NamespaceKind] = [
        NamespaceKind.PID,
        NamespaceKind.NETWORK,
        NamespaceKind.IPC,
        NamespaceKind.UTS,
        NamespaceKind.USER,
        NamespaceKind.CGROUP,
        NamespaceKind.MOUNT,
        NamespaceKind.TIME,
    ]
    for i in range(len(names)):
        assert_equal(kinds[i].name(), names[i])
        assert_equal(String(kinds[i]), names[i])
    # Each value equals itself and no other value of its vocabulary.
    for i in range(len(kinds)):
        for j in range(len(kinds)):
            assert_equal(kinds[i] == kinds[j], i == j)


def test_rlimits_write_their_spec_names() raises:
    var names: List[String] = [
        "RLIMIT_CPU", "RLIMIT_FSIZE", "RLIMIT_DATA", "RLIMIT_STACK",
        "RLIMIT_CORE", "RLIMIT_RSS", "RLIMIT_NPROC", "RLIMIT_NOFILE",
        "RLIMIT_MEMLOCK", "RLIMIT_AS", "RLIMIT_LOCKS", "RLIMIT_SIGPENDING",
        "RLIMIT_MSGQUEUE", "RLIMIT_NICE", "RLIMIT_RTPRIO", "RLIMIT_RTTIME",
    ]
    var kinds: List[RlimitKind] = [
        RlimitKind.CPU, RlimitKind.FSIZE, RlimitKind.DATA, RlimitKind.STACK,
        RlimitKind.CORE, RlimitKind.RSS, RlimitKind.NPROC, RlimitKind.NOFILE,
        RlimitKind.MEMLOCK, RlimitKind.AS, RlimitKind.LOCKS,
        RlimitKind.SIGPENDING, RlimitKind.MSGQUEUE, RlimitKind.NICE,
        RlimitKind.RTPRIO, RlimitKind.RTTIME,
    ]
    for i in range(len(names)):
        assert_equal(String(kinds[i]), names[i])
    # Each value equals itself and no other value of its vocabulary.
    for i in range(len(kinds)):
        for j in range(len(kinds)):
            assert_equal(kinds[i] == kinds[j], i == j)


def test_every_capability_is_listed_once_in_name_order() raises:
    var every = Capability.every()
    assert_equal(len(every), 41)
    assert_equal(String(every[0]), "CAP_AUDIT_CONTROL")
    assert_equal(String(every[len(every) - 1]), "CAP_WAKE_ALARM")
    for i in range(len(every)):
        assert_true(Capability.parse(every[i].name()) == every[i])
        if i > 0:
            # Byte order: `CAP_SYSLOG` before `CAP_SYS_ADMIN`.
            assert_true(every[i - 1].name() < every[i].name())
    assert_true(Capability.SYS_ADMIN == Capability.parse("CAP_SYS_ADMIN"))
    assert_equal(String(Capability.SYSLOG), "CAP_SYSLOG")
    assert_equal(String(Capability.NET_BIND_SERVICE), "CAP_NET_BIND_SERVICE")
    var bads: List[String] = ["SYS_ADMIN", "cap_sys_admin", "CAP_SYS_ADMINS"]
    for bad in bads:
        var refused = False
        try:
            _ = Capability.parse(bad)
        except e:
            refused = True
            assert_equal(String(e), String("oci_runtime: '", bad, "' is not a capability"))
        assert_true(refused, String(bad, " was refused"))
    # Each value equals itself and no other value of its vocabulary.
    for i in range(len(every)):
        for j in range(len(every)):
            assert_equal(every[i] == every[j], i == j)


def test_device_types_write_their_letters() raises:
    var names: List[String] = ["a", "b", "c", "u", "p"]
    var kinds: List[DeviceKind] = [
        DeviceKind.ALL,
        DeviceKind.BLOCK,
        DeviceKind.CHAR,
        DeviceKind.UNBUFFERED,
        DeviceKind.FIFO,
    ]
    for i in range(len(names)):
        assert_equal(String(kinds[i]), names[i])
    # Each value equals itself and no other value of its vocabulary.
    for i in range(len(kinds)):
        for j in range(len(kinds)):
            assert_equal(kinds[i] == kinds[j], i == j)


def test_seccomp_actions_write_their_spec_names() raises:
    var names: List[String] = [
        "SCMP_ACT_KILL", "SCMP_ACT_KILL_THREAD", "SCMP_ACT_KILL_PROCESS",
        "SCMP_ACT_TRAP", "SCMP_ACT_ERRNO", "SCMP_ACT_NOTIFY",
        "SCMP_ACT_TRACE", "SCMP_ACT_LOG", "SCMP_ACT_ALLOW",
    ]
    var kinds: List[SeccompAction] = [
        SeccompAction.KILL, SeccompAction.KILL_THREAD,
        SeccompAction.KILL_PROCESS, SeccompAction.TRAP, SeccompAction.ERRNO,
        SeccompAction.NOTIFY, SeccompAction.TRACE, SeccompAction.LOG,
        SeccompAction.ALLOW,
    ]
    for i in range(len(names)):
        assert_equal(String(kinds[i]), names[i])
        assert_true(SeccompAction.parse(names[i]) == kinds[i])
    var refused = False
    try:
        _ = SeccompAction.parse("SCMP_ACT_KILL_ALL")
    except e:
        refused = True
        assert_equal(String(e), "oci_runtime: 'SCMP_ACT_KILL_ALL' is not a seccomp action")
    assert_true(refused, String("SCMP_ACT_KILL_ALL", " was refused"))
    # Each value equals itself and no other value of its vocabulary.
    for i in range(len(kinds)):
        for j in range(len(kinds)):
            assert_equal(kinds[i] == kinds[j], i == j)


def test_seccomp_operators_write_their_spec_names() raises:
    var names: List[String] = [
        "SCMP_CMP_NE", "SCMP_CMP_LT", "SCMP_CMP_LE", "SCMP_CMP_EQ",
        "SCMP_CMP_GE", "SCMP_CMP_GT", "SCMP_CMP_MASKED_EQ",
    ]
    var kinds: List[SeccompOperator] = [
        SeccompOperator.NE, SeccompOperator.LT, SeccompOperator.LE,
        SeccompOperator.EQ, SeccompOperator.GE, SeccompOperator.GT,
        SeccompOperator.MASKED_EQ,
    ]
    for i in range(len(names)):
        assert_equal(String(kinds[i]), names[i])
        assert_true(SeccompOperator.parse(names[i]) == kinds[i])
    var refused = False
    try:
        _ = SeccompOperator.parse("==")
    except e:
        refused = True
        assert_equal(String(e), "oci_runtime: '==' is not a seccomp operator")
    assert_true(refused, String("==", " was refused"))
    # Each value equals itself and no other value of its vocabulary.
    for i in range(len(kinds)):
        for j in range(len(kinds)):
            assert_equal(kinds[i] == kinds[j], i == j)


def test_seccomp_architectures_write_their_spec_names() raises:
    var names: List[String] = [
        "SCMP_ARCH_NATIVE", "SCMP_ARCH_X86", "SCMP_ARCH_X86_64",
        "SCMP_ARCH_X32", "SCMP_ARCH_ARM", "SCMP_ARCH_AARCH64",
        "SCMP_ARCH_MIPS", "SCMP_ARCH_MIPS64", "SCMP_ARCH_MIPS64N32",
        "SCMP_ARCH_MIPSEL", "SCMP_ARCH_MIPSEL64", "SCMP_ARCH_MIPSEL64N32",
        "SCMP_ARCH_PPC", "SCMP_ARCH_PPC64", "SCMP_ARCH_PPC64LE",
        "SCMP_ARCH_S390", "SCMP_ARCH_S390X", "SCMP_ARCH_RISCV64",
    ]
    var kinds: List[SeccompArch] = [
        SeccompArch.NATIVE, SeccompArch.X86, SeccompArch.X86_64,
        SeccompArch.X32, SeccompArch.ARM, SeccompArch.AARCH64,
        SeccompArch.MIPS, SeccompArch.MIPS64, SeccompArch.MIPS64N32,
        SeccompArch.MIPSEL, SeccompArch.MIPSEL64, SeccompArch.MIPSEL64N32,
        SeccompArch.PPC, SeccompArch.PPC64, SeccompArch.PPC64LE,
        SeccompArch.S390, SeccompArch.S390X, SeccompArch.RISCV64,
    ]
    for i in range(len(names)):
        assert_equal(String(kinds[i]), names[i])
        assert_true(SeccompArch.parse(names[i]) == kinds[i])
    var refused = False
    try:
        _ = SeccompArch.parse("amd64")
    except e:
        refused = True
        assert_equal(String(e), "oci_runtime: 'amd64' is not a seccomp architecture")
    assert_true(refused, String("amd64", " was refused"))
    # Each value equals itself and no other value of its vocabulary.
    for i in range(len(kinds)):
        for j in range(len(kinds)):
            assert_equal(kinds[i] == kinds[j], i == j)


def test_a_value_no_constant_has_writes_a_question_mark() raises:
    """A value made from a number outside the vocabulary (the constructor
    is open) writes `?`, which no runtime takes, rather than another name."""
    assert_equal(String(NamespaceKind(8)), "?")
    assert_equal(String(Capability(-1)), "?")


def test_the_error_kinds_write_their_names() raises:
    var kinds: List[OciRuntimeErrorKind] = [
        OciRuntimeErrorKind.UNKNOWN_NAME,
        OciRuntimeErrorKind.BAD_ID,
        OciRuntimeErrorKind.BAD_PATH,
        OciRuntimeErrorKind.BAD_STATE,
    ]
    var names: List[String] = ["UNKNOWN_NAME", "BAD_ID", "BAD_PATH", "BAD_STATE"]
    for i in range(len(kinds)):
        assert_equal(String(kinds[i]), names[i])
        for j in range(len(kinds)):
            assert_equal(kinds[i] == kinds[j], i == j)


def main() raises:
    TestSuite.discover_tests[__functions_in_module()]().run()
