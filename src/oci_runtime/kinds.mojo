# =============================================================================
# oci_runtime/kinds.mojo — the names of the runtime spec's vocabularies.
# =============================================================================
#
# Each vocabulary of `config.json` that the spec fixes is a type here: a
# namespace type, an rlimit, a capability, a device type, a seccomp action,
# a seccomp operator and a seccomp architecture. Each value writes the name
# the spec gives it, which is what `config.json` holds (the names of the
# Rust `oci-spec` 0.7 crate's serde forms), and `parse(name)` gives the value
# a name stands for, refusing a name the vocabulary does not hold
# (`UNKNOWN_NAME`): what the caller reads from a profile or a setting is
# checked once, where it is read.
# =============================================================================

from oci_runtime.error import OciRuntimeError, OciRuntimeErrorKind


def _index_of(
    names: List[String], name: String, what: String
) raises OciRuntimeError -> Int:
    """The place of `name` in `names`; `UNKNOWN_NAME` naming `what` when it
    is not there."""
    for i in range(len(names)):
        if names[i] == name:
            return i
    raise OciRuntimeError(
        OciRuntimeErrorKind.UNKNOWN_NAME,
        String("'", name, "' is not ", what),
    )


def _name_at(names: List[String], value: Int) -> String:
    """The name of `value`, or `?` for a value no constant has."""
    if value < 0 or value >= len(names):
        return "?"
    return names[value].copy()


def _namespace_names() -> List[String]:
    var names: List[String] = [
        "pid",
        "network",
        "ipc",
        "uts",
        "user",
        "cgroup",
        "mount",
        "time",
    ]
    return names^


@fieldwise_init
struct NamespaceKind(Equatable, ImplicitlyCopyable, Writable):
    """A namespace type of `linux.namespaces` (`"type"`). It writes its
    name (`pid`, `network`, ...)."""

    var _value: Int

    comptime PID = NamespaceKind(0)
    comptime NETWORK = NamespaceKind(1)
    comptime IPC = NamespaceKind(2)
    comptime UTS = NamespaceKind(3)
    comptime USER = NamespaceKind(4)
    comptime CGROUP = NamespaceKind(5)
    comptime MOUNT = NamespaceKind(6)
    comptime TIME = NamespaceKind(7)

    @staticmethod
    def parse(name: String) raises OciRuntimeError -> NamespaceKind:
        """The namespace type `name` names (`pid`, `network`, ..., as
        `config.json` writes them; not `net` or `mnt`)."""
        return NamespaceKind(_index_of(_namespace_names(), name, "a namespace type"))

    def name(self) -> String:
        return _name_at(_namespace_names(), self._value)

    def __eq__(self, other: Self) -> Bool:
        return self._value == other._value

    def write_to(self, mut writer: Some[Writer]):
        writer.write(self.name())


def _rlimit_names() -> List[String]:
    var names: List[String] = [
        "RLIMIT_CPU",
        "RLIMIT_FSIZE",
        "RLIMIT_DATA",
        "RLIMIT_STACK",
        "RLIMIT_CORE",
        "RLIMIT_RSS",
        "RLIMIT_NPROC",
        "RLIMIT_NOFILE",
        "RLIMIT_MEMLOCK",
        "RLIMIT_AS",
        "RLIMIT_LOCKS",
        "RLIMIT_SIGPENDING",
        "RLIMIT_MSGQUEUE",
        "RLIMIT_NICE",
        "RLIMIT_RTPRIO",
        "RLIMIT_RTTIME",
    ]
    return names^


@fieldwise_init
struct RlimitKind(Equatable, ImplicitlyCopyable, Writable):
    """A resource of `process.rlimits` (`"type"`). It writes its name
    (`RLIMIT_NOFILE`, ...)."""

    var _value: Int

    comptime CPU = RlimitKind(0)
    comptime FSIZE = RlimitKind(1)
    comptime DATA = RlimitKind(2)
    comptime STACK = RlimitKind(3)
    comptime CORE = RlimitKind(4)
    comptime RSS = RlimitKind(5)
    comptime NPROC = RlimitKind(6)
    comptime NOFILE = RlimitKind(7)
    comptime MEMLOCK = RlimitKind(8)
    comptime AS = RlimitKind(9)
    comptime LOCKS = RlimitKind(10)
    comptime SIGPENDING = RlimitKind(11)
    comptime MSGQUEUE = RlimitKind(12)
    comptime NICE = RlimitKind(13)
    comptime RTPRIO = RlimitKind(14)
    comptime RTTIME = RlimitKind(15)

    @staticmethod
    def parse(name: String) raises OciRuntimeError -> RlimitKind:
        """The resource `name` names (`RLIMIT_NOFILE`, ...)."""
        return RlimitKind(_index_of(_rlimit_names(), name, "an rlimit"))

    def name(self) -> String:
        return _name_at(_rlimit_names(), self._value)

    def __eq__(self, other: Self) -> Bool:
        return self._value == other._value

    def write_to(self, mut writer: Some[Writer]):
        writer.write(self.name())


def _capability_names() -> List[String]:
    var names: List[String] = [
        "CAP_AUDIT_CONTROL",
        "CAP_AUDIT_READ",
        "CAP_AUDIT_WRITE",
        "CAP_BLOCK_SUSPEND",
        "CAP_BPF",
        "CAP_CHECKPOINT_RESTORE",
        "CAP_CHOWN",
        "CAP_DAC_OVERRIDE",
        "CAP_DAC_READ_SEARCH",
        "CAP_FOWNER",
        "CAP_FSETID",
        "CAP_IPC_LOCK",
        "CAP_IPC_OWNER",
        "CAP_KILL",
        "CAP_LEASE",
        "CAP_LINUX_IMMUTABLE",
        "CAP_MAC_ADMIN",
        "CAP_MAC_OVERRIDE",
        "CAP_MKNOD",
        "CAP_NET_ADMIN",
        "CAP_NET_BIND_SERVICE",
        "CAP_NET_BROADCAST",
        "CAP_NET_RAW",
        "CAP_PERFMON",
        "CAP_SETFCAP",
        "CAP_SETGID",
        "CAP_SETPCAP",
        "CAP_SETUID",
        "CAP_SYSLOG",
        "CAP_SYS_ADMIN",
        "CAP_SYS_BOOT",
        "CAP_SYS_CHROOT",
        "CAP_SYS_MODULE",
        "CAP_SYS_NICE",
        "CAP_SYS_PACCT",
        "CAP_SYS_PTRACE",
        "CAP_SYS_RAWIO",
        "CAP_SYS_RESOURCE",
        "CAP_SYS_TIME",
        "CAP_SYS_TTY_CONFIG",
        "CAP_WAKE_ALARM",
    ]
    return names^


@fieldwise_init
struct Capability(Equatable, ImplicitlyCopyable, Writable):
    """A Linux capability as `process.capabilities` names it (`CAP_KILL`,
    ...): the constants are the capability's name without `CAP_`, in name
    order. It writes its name."""

    var _value: Int

    comptime AUDIT_CONTROL = Capability(0)
    comptime AUDIT_READ = Capability(1)
    comptime AUDIT_WRITE = Capability(2)
    comptime BLOCK_SUSPEND = Capability(3)
    comptime BPF = Capability(4)
    comptime CHECKPOINT_RESTORE = Capability(5)
    comptime CHOWN = Capability(6)
    comptime DAC_OVERRIDE = Capability(7)
    comptime DAC_READ_SEARCH = Capability(8)
    comptime FOWNER = Capability(9)
    comptime FSETID = Capability(10)
    comptime IPC_LOCK = Capability(11)
    comptime IPC_OWNER = Capability(12)
    comptime KILL = Capability(13)
    comptime LEASE = Capability(14)
    comptime LINUX_IMMUTABLE = Capability(15)
    comptime MAC_ADMIN = Capability(16)
    comptime MAC_OVERRIDE = Capability(17)
    comptime MKNOD = Capability(18)
    comptime NET_ADMIN = Capability(19)
    comptime NET_BIND_SERVICE = Capability(20)
    comptime NET_BROADCAST = Capability(21)
    comptime NET_RAW = Capability(22)
    comptime PERFMON = Capability(23)
    comptime SETFCAP = Capability(24)
    comptime SETGID = Capability(25)
    comptime SETPCAP = Capability(26)
    comptime SETUID = Capability(27)
    comptime SYSLOG = Capability(28)
    comptime SYS_ADMIN = Capability(29)
    comptime SYS_BOOT = Capability(30)
    comptime SYS_CHROOT = Capability(31)
    comptime SYS_MODULE = Capability(32)
    comptime SYS_NICE = Capability(33)
    comptime SYS_PACCT = Capability(34)
    comptime SYS_PTRACE = Capability(35)
    comptime SYS_RAWIO = Capability(36)
    comptime SYS_RESOURCE = Capability(37)
    comptime SYS_TIME = Capability(38)
    comptime SYS_TTY_CONFIG = Capability(39)
    comptime WAKE_ALARM = Capability(40)

    @staticmethod
    def every() -> List[Capability]:
        """Every capability, in name order: the set a container that runs
        with the host's privileges holds."""
        var out = List[Capability]()
        for i in range(len(_capability_names())):
            out.append(Capability(i))
        return out^

    @staticmethod
    def parse(name: String) raises OciRuntimeError -> Capability:
        """The capability `name` names (`CAP_` and its name in capitals)."""
        return Capability(_index_of(_capability_names(), name, "a capability"))

    def name(self) -> String:
        return _name_at(_capability_names(), self._value)

    def __eq__(self, other: Self) -> Bool:
        return self._value == other._value

    def write_to(self, mut writer: Some[Writer]):
        writer.write(self.name())


def _device_names() -> List[String]:
    var names: List[String] = ["a", "b", "c", "u", "p"]
    return names^


@fieldwise_init
struct DeviceKind(Equatable, ImplicitlyCopyable, Writable):
    """A device type of `linux.devices` and of the device rules of
    `linux.resources.devices`: `a` (all, rules only), `b` (block), `c` and
    `u` (character, unbuffered), `p` (FIFO). It writes its letter."""

    var _value: Int

    comptime ALL = DeviceKind(0)
    comptime BLOCK = DeviceKind(1)
    comptime CHAR = DeviceKind(2)
    comptime UNBUFFERED = DeviceKind(3)
    comptime FIFO = DeviceKind(4)

    @staticmethod
    def parse(name: String) raises OciRuntimeError -> DeviceKind:
        """The device type the letter `name` names."""
        return DeviceKind(_index_of(_device_names(), name, "a device type"))

    def name(self) -> String:
        return _name_at(_device_names(), self._value)

    def __eq__(self, other: Self) -> Bool:
        return self._value == other._value

    def write_to(self, mut writer: Some[Writer]):
        writer.write(self.name())


def _action_names() -> List[String]:
    var names: List[String] = [
        "SCMP_ACT_KILL",
        "SCMP_ACT_KILL_THREAD",
        "SCMP_ACT_KILL_PROCESS",
        "SCMP_ACT_TRAP",
        "SCMP_ACT_ERRNO",
        "SCMP_ACT_NOTIFY",
        "SCMP_ACT_TRACE",
        "SCMP_ACT_LOG",
        "SCMP_ACT_ALLOW",
    ]
    return names^


@fieldwise_init
struct SeccompAction(Equatable, ImplicitlyCopyable, Writable):
    """What a seccomp filter does with a call: `linux.seccomp`'s
    `defaultAction` and each syscall entry's `action`. It writes its name
    (`SCMP_ACT_ALLOW`, ...)."""

    var _value: Int

    comptime KILL = SeccompAction(0)
    comptime KILL_THREAD = SeccompAction(1)
    comptime KILL_PROCESS = SeccompAction(2)
    comptime TRAP = SeccompAction(3)
    comptime ERRNO = SeccompAction(4)
    comptime NOTIFY = SeccompAction(5)
    comptime TRACE = SeccompAction(6)
    comptime LOG = SeccompAction(7)
    comptime ALLOW = SeccompAction(8)

    @staticmethod
    def parse(name: String) raises OciRuntimeError -> SeccompAction:
        """The action `name` names (`SCMP_ACT_` and its name)."""
        return SeccompAction(_index_of(_action_names(), name, "a seccomp action"))

    def name(self) -> String:
        return _name_at(_action_names(), self._value)

    def __eq__(self, other: Self) -> Bool:
        return self._value == other._value

    def write_to(self, mut writer: Some[Writer]):
        writer.write(self.name())


def _operator_names() -> List[String]:
    var names: List[String] = [
        "SCMP_CMP_NE",
        "SCMP_CMP_LT",
        "SCMP_CMP_LE",
        "SCMP_CMP_EQ",
        "SCMP_CMP_GE",
        "SCMP_CMP_GT",
        "SCMP_CMP_MASKED_EQ",
    ]
    return names^


@fieldwise_init
struct SeccompOperator(Equatable, ImplicitlyCopyable, Writable):
    """How a seccomp argument rule compares (`"op"`). It writes its name
    (`SCMP_CMP_EQ`, ...)."""

    var _value: Int

    comptime NE = SeccompOperator(0)
    comptime LT = SeccompOperator(1)
    comptime LE = SeccompOperator(2)
    comptime EQ = SeccompOperator(3)
    comptime GE = SeccompOperator(4)
    comptime GT = SeccompOperator(5)
    comptime MASKED_EQ = SeccompOperator(6)

    @staticmethod
    def parse(name: String) raises OciRuntimeError -> SeccompOperator:
        """The operator `name` names (`SCMP_CMP_` and its name)."""
        return SeccompOperator(
            _index_of(_operator_names(), name, "a seccomp operator")
        )

    def name(self) -> String:
        return _name_at(_operator_names(), self._value)

    def __eq__(self, other: Self) -> Bool:
        return self._value == other._value

    def write_to(self, mut writer: Some[Writer]):
        writer.write(self.name())


def _arch_names() -> List[String]:
    var names: List[String] = [
        "SCMP_ARCH_NATIVE",
        "SCMP_ARCH_X86",
        "SCMP_ARCH_X86_64",
        "SCMP_ARCH_X32",
        "SCMP_ARCH_ARM",
        "SCMP_ARCH_AARCH64",
        "SCMP_ARCH_MIPS",
        "SCMP_ARCH_MIPS64",
        "SCMP_ARCH_MIPS64N32",
        "SCMP_ARCH_MIPSEL",
        "SCMP_ARCH_MIPSEL64",
        "SCMP_ARCH_MIPSEL64N32",
        "SCMP_ARCH_PPC",
        "SCMP_ARCH_PPC64",
        "SCMP_ARCH_PPC64LE",
        "SCMP_ARCH_S390",
        "SCMP_ARCH_S390X",
        "SCMP_ARCH_RISCV64",
    ]
    return names^


@fieldwise_init
struct SeccompArch(Equatable, ImplicitlyCopyable, Writable):
    """An architecture a seccomp filter applies to
    (`linux.seccomp.architectures`). It writes its name
    (`SCMP_ARCH_X86_64`, ...)."""

    var _value: Int

    comptime NATIVE = SeccompArch(0)
    comptime X86 = SeccompArch(1)
    comptime X86_64 = SeccompArch(2)
    comptime X32 = SeccompArch(3)
    comptime ARM = SeccompArch(4)
    comptime AARCH64 = SeccompArch(5)
    comptime MIPS = SeccompArch(6)
    comptime MIPS64 = SeccompArch(7)
    comptime MIPS64N32 = SeccompArch(8)
    comptime MIPSEL = SeccompArch(9)
    comptime MIPSEL64 = SeccompArch(10)
    comptime MIPSEL64N32 = SeccompArch(11)
    comptime PPC = SeccompArch(12)
    comptime PPC64 = SeccompArch(13)
    comptime PPC64LE = SeccompArch(14)
    comptime S390 = SeccompArch(15)
    comptime S390X = SeccompArch(16)
    comptime RISCV64 = SeccompArch(17)

    @staticmethod
    def parse(name: String) raises OciRuntimeError -> SeccompArch:
        """The architecture `name` names (`SCMP_ARCH_` and its name)."""
        return SeccompArch(_index_of(_arch_names(), name, "a seccomp architecture"))

    def name(self) -> String:
        return _name_at(_arch_names(), self._value)

    def __eq__(self, other: Self) -> Bool:
        return self._value == other._value

    def write_to(self, mut writer: Some[Writer]):
        writer.write(self.name())
