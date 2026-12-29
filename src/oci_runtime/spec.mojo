# =============================================================================
# oci_runtime/spec.mojo — the OCI runtime spec's `config.json` as values.
# =============================================================================
#
# The parts of the runtime spec (version 1.0) a Linux container runtime
# such as `crun` reads that jobscheduler's container code writes: the root,
# the process (its user, arguments, environment, folder, capabilities,
# rlimits), the mounts, the hostname, the annotations, and the `linux`
# section (id mappings, namespaces, the cgroup, resources, devices, the
# seccomp filter, masked and read-only paths).
#
# A field that is an `Optional` is left out of `config.json` when it is
# `None`; an empty list or map that is given is written (`[]`, `{}`). Every
# other field is always written. `config_json` (write.mojo) writes a `Spec`.
# =============================================================================

from oci_runtime.kinds import (
    Capability,
    DeviceKind,
    NamespaceKind,
    RlimitKind,
    SeccompAction,
    SeccompArch,
    SeccompOperator,
)
from oci_runtime.map import StringMap


@fieldwise_init
struct Root(Copyable, Movable):
    """`root`: the container's root folder, on the host, and whether it is
    mounted read-only."""

    var path: String
    var readonly: Bool


@fieldwise_init
struct User(Copyable, Movable):
    """`process.user`: the ids the process runs as, inside its user
    namespace."""

    var uid: UInt32
    var gid: UInt32


@fieldwise_init
struct Capabilities(Copyable, Movable):
    """`process.capabilities`: the five capability sets. The writer writes
    each in name order, each capability once, so the order and repeats of a
    list do not change a byte."""

    var bounding: List[Capability]
    var effective: List[Capability]
    var inheritable: List[Capability]
    var permitted: List[Capability]
    var ambient: List[Capability]


@fieldwise_init
struct Rlimit(Copyable, Movable):
    """One entry of `process.rlimits`."""

    var kind: RlimitKind
    var hard: UInt64
    var soft: UInt64


struct Process(Copyable, Movable):
    """`process`: what the container runs, as whom, where, with what."""

    var terminal: Bool
    var user: User
    var args: List[String]
    var env: List[String]
    """Each `NAME=value`, in the order given."""
    var cwd: String
    var capabilities: Capabilities
    var rlimits: List[Rlimit]
    var no_new_privileges: Bool
    var oom_score_adj: Optional[Int32]
    """Left out when `None`: the process keeps its parent's."""

    def __init__(
        out self,
        *,
        user: User,
        var args: List[String],
        var env: List[String],
        cwd: String,
        var capabilities: Capabilities,
        var rlimits: List[Rlimit],
        no_new_privileges: Bool,
        var oom_score_adj: Optional[Int32] = None,
        terminal: Bool = False,
    ):
        self.terminal = terminal
        self.user = user.copy()
        self.args = args^
        self.env = env^
        self.cwd = cwd.copy()
        self.capabilities = capabilities^
        self.rlimits = rlimits^
        self.no_new_privileges = no_new_privileges
        self.oom_score_adj = oom_score_adj^


@fieldwise_init
struct Mount(Copyable, Movable):
    """One entry of `mounts`: `kind` is the mount's `type` (`bind`,
    `tmpfs`, `overlay`, ...)."""

    var destination: String
    var kind: String
    var source: String
    var options: List[String]


@fieldwise_init
struct IdMapping(Copyable, Movable):
    """One entry of `linux.uidMappings` or `linux.gidMappings`: `size` ids
    from `container_id` inside map to the ids from `host_id` outside."""

    var container_id: UInt32
    var host_id: UInt32
    var size: UInt32


struct DeviceRule(Copyable, Movable):
    """One rule of `linux.resources.devices`, the device cgroup: whether it
    allows or denies `access` (`r`, `w`, `m` letters) to the devices of
    `kind`, `major` and `minor`; a part left `None` matches every device."""

    var allow: Bool
    var kind: Optional[DeviceKind]
    var major: Optional[Int64]
    var minor: Optional[Int64]
    var access: String

    def __init__(
        out self,
        *,
        allow: Bool,
        access: String,
        var kind: Optional[DeviceKind] = None,
        var major: Optional[Int64] = None,
        var minor: Optional[Int64] = None,
    ):
        self.allow = allow
        self.kind = kind^
        self.major = major^
        self.minor = minor^
        self.access = access.copy()


struct Device(Copyable, Movable):
    """One entry of `linux.devices`: a device node made in the container.
    `file_mode` is the node's mode bits (written as a decimal number)."""

    var path: String
    var kind: DeviceKind
    var major: Int64
    var minor: Int64
    var file_mode: Optional[UInt32]
    var uid: Optional[UInt32]
    var gid: Optional[UInt32]

    def __init__(
        out self,
        *,
        path: String,
        kind: DeviceKind,
        major: Int64,
        minor: Int64,
        var file_mode: Optional[UInt32] = None,
        var uid: Optional[UInt32] = None,
        var gid: Optional[UInt32] = None,
    ):
        self.path = path.copy()
        self.kind = kind
        self.major = major
        self.minor = minor
        self.file_mode = file_mode^
        self.uid = uid^
        self.gid = gid^


struct Resources(Copyable, Movable):
    """`linux.resources`: the device cgroup rules, the pids limit and the
    cgroup v2 files to write (`unified`, file name to content)."""

    var devices: Optional[List[DeviceRule]]
    var pids_limit: Optional[Int64]
    """`pids.limit`; the `pids` object is left out when `None`."""
    var unified: Optional[StringMap]

    def __init__(
        out self,
        *,
        var devices: Optional[List[DeviceRule]] = None,
        var pids_limit: Optional[Int64] = None,
        var unified: Optional[StringMap] = None,
    ):
        self.devices = devices^
        self.pids_limit = pids_limit^
        self.unified = unified^


struct SeccompArg(Copyable, Movable):
    """One argument rule of a syscall entry: argument `index` compared to
    `value` (and `value_two`, the mask of `MASKED_EQ`) by `op`."""

    var index: UInt64
    var value: UInt64
    var value_two: Optional[UInt64]
    var op: SeccompOperator

    def __init__(
        out self,
        *,
        index: UInt64,
        value: UInt64,
        op: SeccompOperator,
        var value_two: Optional[UInt64] = None,
    ):
        self.index = index
        self.value = value
        self.value_two = value_two^
        self.op = op


struct Syscall(Copyable, Movable):
    """One entry of `linux.seccomp.syscalls`: what the filter does with the
    calls `names` (and the errno it returns, for `ERRNO`), when every rule
    of `args` holds."""

    var names: List[String]
    var action: SeccompAction
    var errno_ret: Optional[UInt32]
    var args: Optional[List[SeccompArg]]

    def __init__(
        out self,
        *,
        var names: List[String],
        action: SeccompAction,
        var errno_ret: Optional[UInt32] = None,
        var args: Optional[List[SeccompArg]] = None,
    ):
        self.names = names^
        self.action = action
        self.errno_ret = errno_ret^
        self.args = args^


struct Seccomp(Copyable, Movable):
    """`linux.seccomp`: the filter `crun` loads before the process starts."""

    var default_action: SeccompAction
    var default_errno_ret: Optional[UInt32]
    var architectures: List[SeccompArch]
    var syscalls: List[Syscall]

    def __init__(
        out self,
        *,
        default_action: SeccompAction,
        var architectures: List[SeccompArch],
        var syscalls: List[Syscall],
        var default_errno_ret: Optional[UInt32] = None,
    ):
        self.default_action = default_action
        self.default_errno_ret = default_errno_ret^
        self.architectures = architectures^
        self.syscalls = syscalls^


struct Linux(Copyable, Movable):
    """`linux`: the Linux-only settings. `namespaces` are each made new (no
    `path`); `cgroups_path` is the container's cgroup, as the cgroup file
    system names it."""

    var uid_mappings: Optional[List[IdMapping]]
    var gid_mappings: Optional[List[IdMapping]]
    var namespaces: List[NamespaceKind]
    var cgroups_path: String
    var resources: Optional[Resources]
    var devices: Optional[List[Device]]
    var seccomp: Optional[Seccomp]
    var masked_paths: List[String]
    var readonly_paths: List[String]

    def __init__(
        out self,
        *,
        var namespaces: List[NamespaceKind],
        cgroups_path: String,
        var masked_paths: List[String],
        var readonly_paths: List[String],
        var uid_mappings: Optional[List[IdMapping]] = None,
        var gid_mappings: Optional[List[IdMapping]] = None,
        var resources: Optional[Resources] = None,
        var devices: Optional[List[Device]] = None,
        var seccomp: Optional[Seccomp] = None,
    ):
        self.uid_mappings = uid_mappings^
        self.gid_mappings = gid_mappings^
        self.namespaces = namespaces^
        self.cgroups_path = cgroups_path.copy()
        self.resources = resources^
        self.devices = devices^
        self.seccomp = seccomp^
        self.masked_paths = masked_paths^
        self.readonly_paths = readonly_paths^


struct Spec(Copyable, Movable):
    """A whole `config.json`. `oci_version` is the spec version the file
    declares (`ociVersion`)."""

    var oci_version: String
    var root: Root
    var hostname: Optional[String]
    var process: Process
    var mounts: List[Mount]
    var linux: Linux
    var annotations: Optional[StringMap]

    def __init__(
        out self,
        *,
        oci_version: String,
        root: Root,
        var process: Process,
        var mounts: List[Mount],
        var linux: Linux,
        var hostname: Optional[String] = None,
        var annotations: Optional[StringMap] = None,
    ):
        self.oci_version = oci_version.copy()
        self.root = root.copy()
        self.hostname = hostname^
        self.process = process^
        self.mounts = mounts^
        self.linux = linux^
        self.annotations = annotations^
