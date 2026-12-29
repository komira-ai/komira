# =============================================================================
# oci_runtime/tests/test_config_goldens.mojo — `config_json` against the
# files jobscheduler's Rust writer wrote.
# =============================================================================
#
# Holds that the values of jobscheduler's reference job (`spec()` of
# `crates/js-contain/src/container.rs`'s tests, placed as `config_of` in
# `crates/js-contain/src/oci/spec.rs` places it) written by `config_json`
# are, byte for byte, the Rust writer's golden files in tests/golden/,
# copied from `crates/js-contain/tests/fixtures/`:
#
#   - oci-action-config.golden.json: a contained job;
#   - oci-action-config-fuse-device.golden.json: the same job given
#     `/dev/fuse` (`linux.devices` and the device cgroup rules);
#   - oci-host-config.golden.json: a host job (no hostname, annotations,
#     mappings or seccomp; empty lists written; every capability).
#
# The Rust test writes a contained job's seccomp entries as their count
# (`"syscalls": "26 entries"`), so the test does the same to the text
# `config_json` wrote before it compares; the entries it gives are those of
# tests/fixtures/seccomp_syscalls_amd64.json, the pinned profile of
# `crates/js-contain/src/oci/seccomp.json` resolved for amd64 and no
# capability by the rules of `from_profile` (`hardening.rs`).
# =============================================================================

from std.testing import TestSuite, assert_equal, assert_true

from json import JsonValue, parse_json_value
from oci_runtime import (
    Capabilities,
    Capability,
    Device,
    DeviceKind,
    DeviceRule,
    IdMapping,
    Linux,
    Mount,
    NamespaceKind,
    Process,
    Resources,
    Rlimit,
    RlimitKind,
    Root,
    Seccomp,
    SeccompAction,
    SeccompArch,
    SeccompArg,
    SeccompOperator,
    Spec,
    StringMap,
    Syscall,
    User,
    config_json,
)

comptime _GOLDEN = "src/oci_runtime/tests/golden/"
comptime _SYSCALLS = "src/oci_runtime/tests/fixtures/seccomp_syscalls_amd64.json"


def _read(path: String) raises -> String:
    with open(path, "r") as f:
        return f.read()


def _mount(
    destination: String, kind: String, source: String, var options: List[String]
) -> Mount:
    return Mount(destination, kind, source, options^)


def _syscalls() raises -> List[Syscall]:
    """The entries of the resolved profile, read from the fixture."""
    var doc = parse_json_value(_read(_SYSCALLS))
    var out = List[Syscall]()
    for i in range(doc.array_len()):
        var entry = doc.element_at(i)
        var names = List[String]()
        var listed = entry.get("names")
        for j in range(listed.array_len()):
            names.append(listed.element_at(j).as_string())
        var errno: Optional[UInt32] = None
        if entry.has("errnoRet"):
            errno = UInt32(entry.get("errnoRet").as_uint64())
        var args: Optional[List[SeccompArg]] = None
        if entry.has("args"):
            var rules = List[SeccompArg]()
            var given = entry.get("args")
            for j in range(given.array_len()):
                var arg = given.element_at(j)
                rules.append(
                    SeccompArg(
                        index=arg.get("index").as_uint64(),
                        value=arg.get("value").as_uint64(),
                        op=SeccompOperator.parse(arg.get("op").as_string()),
                        value_two=Optional[UInt64](
                            arg.get("valueTwo").as_uint64()
                        ),
                    )
                )
            args = rules^
        out.append(
            Syscall(
                names=names^,
                action=SeccompAction.parse(entry.get("action").as_string()),
                errno_ret=errno,
                args=args^,
            )
        )
    return out^


def _summarised(text: String) raises -> String:
    """`text` with its `"syscalls": [...]` array written as its count, as
    the Rust golden test writes it (`"syscalls": "26 entries"`)."""
    var lines = text.split("\n")
    var out = String()
    var i = 0
    var found = False
    while i < len(lines):
        var line = String(lines[i])
        if line.endswith('"syscalls": ['):
            found = True
            var key = String('"syscalls": [')
            var indent = String(line[byte=0 : line.byte_length() - key.byte_length()])
            var entries = 0
            i += 1
            while not String(lines[i]).startswith(indent + "]"):
                if String(lines[i]) == indent + "  {":
                    entries += 1
                i += 1
            var close = String(lines[i])
            var tail = String(close[byte=indent.byte_length() + 1 : close.byte_length()])
            out += String(indent, '"syscalls": "', entries, ' entries"', tail)
        else:
            out += line
        if i < len(lines) - 1:
            out += "\n"
        i += 1
    assert_true(found, "a syscalls array was written")
    return out^


def _rlimits() -> List[Rlimit]:
    var out = List[Rlimit]()
    out.append(Rlimit(RlimitKind.NOFILE, 103, 103))
    out.append(Rlimit(RlimitKind.NPROC, 104, 104))
    out.append(Rlimit(RlimitKind.CORE, 0, 0))
    return out^


def _unified() -> StringMap:
    var files = StringMap()
    files.set("memory.oom.group", "1")
    return files^


def _none() -> List[Capability]:
    return List[Capability]()


def _action_mounts() -> List[Mount]:
    var out = List[Mount]()
    out.append(_mount("/proc", "proc", "proc", ["nosuid", "noexec", "nodev"]))
    out.append(_mount("/dev", "tmpfs", "tmpfs", ["nosuid", "strictatime", "mode=755", "size=65536k"]))
    out.append(_mount("/dev/pts", "devpts", "devpts", ["nosuid", "noexec", "newinstance", "ptmxmode=0666", "mode=0620"]))
    out.append(_mount("/dev/shm", "tmpfs", "shm", ["nosuid", "noexec", "nodev", "mode=1777", "size=102m"]))
    out.append(_mount("/dev/mqueue", "mqueue", "mqueue", ["nosuid", "noexec", "nodev"]))
    out.append(_mount("/sys", "sysfs", "sysfs", ["nosuid", "noexec", "nodev", "ro"]))
    out.append(_mount("/sys/fs/cgroup", "cgroup", "cgroup", ["nosuid", "noexec", "nodev", "relatime", "ro"]))
    out.append(_mount("/dev/js-init", "bind", "/scratch/oci-bin/js-init", ["rbind", "ro", "nosuid", "nodev"]))
    out.append(_mount("/etc/hosts", "bind", "/scratch/lease-1-2/etc/hosts", ["rbind", "ro", "nosuid", "noexec", "nodev"]))
    out.append(_mount("/etc/hostname", "bind", "/scratch/lease-1-2/etc/hostname", ["rbind", "ro", "nosuid", "noexec", "nodev"]))
    out.append(_mount("/etc/resolv.conf", "bind", "/scratch/lease-1-2/etc/resolv.conf", ["rbind", "ro", "nosuid", "noexec", "nodev"]))
    out.append(_mount("/job/root", "overlay", "overlay", ["lowerdir=/scratch/lease-1-2/root,upperdir=/scratch/lease-1-2/upper,workdir=/scratch/lease-1-2/work,userxattr,metacopy=off,redirect_dir=nofollow,index=off,xino=off", "nosuid", "nodev"]))
    out.append(_mount("/run", "tmpfs", "tmpfs", ["nosuid", "noexec", "nodev", "mode=1777", "size=106m"]))
    out.append(_mount("/root", "bind", "/scratch/lease-1-2/rw/home", ["rbind", "rw", "nosuid", "nodev"]))
    out.append(_mount("/scratch", "bind", "/scratch/lease-1-2/job", ["rbind", "rw", "nosuid", "nodev"]))
    out.append(_mount("/tmp", "bind", "/scratch/.tmp-lease-1-2/tmp", ["bind", "rw", "nosuid", "nodev", "noexec"]))
    out.append(_mount("/var/tmp", "bind", "/scratch/.tmp-lease-1-2/var-tmp", ["bind", "rw", "nosuid", "nodev", "noexec"]))
    out.append(_mount("/workspace", "bind", "/srv/mount-root", ["rbind", "rw", "nosuid", "nodev"]))
    out.append(_mount("/run/js-files", "bind", "/run/js-agent/files/1-2", ["rbind", "ro", "nosuid", "nodev"]))
    return out^


def _action(fuse_device: Bool) raises -> Spec:
    """The reference job's contained config; given `/dev/fuse` when
    `fuse_device`."""
    var process = Process(
        user=User(1000, 1000),
        args=["/dev/js-init", "--", "tool", "--flag", "a b"],
        env=["PATH=/bin", "HOSTNAME=localhost", "HOME=/root"],
        cwd="/job/root/pkg",
        capabilities=Capabilities(_none(), _none(), _none(), _none(), _none()),
        rlimits=_rlimits(),
        no_new_privileges=True,
        oom_score_adj=Optional[Int32](0),
    )
    var uids = List[IdMapping]()
    uids.append(IdMapping(0, 100000, 65536))
    var gids = List[IdMapping]()
    gids.append(IdMapping(0, 200000, 65536))
    var namespaces: List[NamespaceKind] = [
        NamespaceKind.PID,
        NamespaceKind.NETWORK,
        NamespaceKind.IPC,
        NamespaceKind.UTS,
        NamespaceKind.USER,
        NamespaceKind.CGROUP,
        NamespaceKind.MOUNT,
    ]
    var arches: List[SeccompArch] = [
        SeccompArch.X86_64,
        SeccompArch.X86,
        SeccompArch.X32,
    ]
    var seccomp = Seccomp(
        default_action=SeccompAction.ERRNO,
        architectures=arches^,
        syscalls=_syscalls(),
        default_errno_ret=Optional[UInt32](38),
    )
    var rules: Optional[List[DeviceRule]] = None
    var devices: Optional[List[Device]] = None
    if fuse_device:
        var given = List[DeviceRule]()
        given.append(DeviceRule(allow=False, access="rwm"))
        given.append(
            DeviceRule(
                allow=True,
                access="rw",
                kind=Optional[DeviceKind](DeviceKind.CHAR),
                major=Optional[Int64](10),
                minor=Optional[Int64](229),
            )
        )
        rules = given^
        var nodes = List[Device]()
        nodes.append(
            Device(
                path="/dev/fuse",
                kind=DeviceKind.CHAR,
                major=10,
                minor=229,
                file_mode=Optional[UInt32](0o666),
                uid=Optional[UInt32](0),
                gid=Optional[UInt32](0),
            )
        )
        devices = nodes^
    var linux = Linux(
        namespaces=namespaces^,
        cgroups_path="/js.slice/actions/lease-1-2/ctr",
        masked_paths=[
            "/proc/acpi",
            "/proc/kcore",
            "/proc/keys",
            "/proc/latency_stats",
            "/proc/sched_debug",
            "/proc/scsi",
            "/proc/timer_list",
            "/proc/timer_stats",
            "/sys/dev/block",
            "/sys/devices/virtual/powercap",
            "/sys/firmware",
            "/sys/fs/selinux",
        ],
        readonly_paths=[
            "/proc/asound",
            "/proc/bus",
            "/proc/fs",
            "/proc/irq",
            "/proc/sys",
            "/proc/sysrq-trigger",
        ],
        uid_mappings=uids^,
        gid_mappings=gids^,
        resources=Resources(
            devices=rules^,
            pids_limit=Optional[Int64](101),
            unified=_unified(),
        ),
        devices=devices^,
        seccomp=seccomp^,
    )
    return Spec(
        oci_version="1.0.0",
        root=Root("/scratch/oci-images/aaaa/rootfs", True),
        process=process^,
        mounts=_action_mounts(),
        linux=linux^,
        hostname=Optional[String]("localhost"),
        annotations=StringMap(),
    )


def _host() -> Spec:
    """The reference job's config as a host container: every capability
    (given here in reverse order, and one twice: the writer sorts and
    writes each once, as `oci-spec`'s hash sets and `render` do)."""
    var every = Capability.every()
    var given = List[Capability]()
    for i in range(len(every) - 1, -1, -1):
        given.append(every[i])
    given.append(Capability.SYS_ADMIN)
    var process = Process(
        user=User(0, 0),
        args=[
            "/scratch/oci-bin/js-init",
            "--end-descendants",
            "--",
            "tool",
            "--flag",
            "a b",
        ],
        env=["PATH=/bin", "HOME=/root"],
        cwd="/scratch/runs/r1",
        capabilities=Capabilities(
            given.copy(), given.copy(), given.copy(), given.copy(), given.copy()
        ),
        rlimits=_rlimits(),
        no_new_privileges=False,
        oom_score_adj=Optional[Int32](0),
    )
    var linux = Linux(
        namespaces=List[NamespaceKind](),
        cgroups_path="/js.slice/actions/lease-1-2/ctr",
        masked_paths=List[String](),
        readonly_paths=List[String](),
        resources=Resources(pids_limit=Optional[Int64](101), unified=_unified()),
    )
    return Spec(
        oci_version="1.0.0",
        root=Root("/", False),
        process=process^,
        mounts=List[Mount](),
        linux=linux^,
    )


def test_a_contained_job_is_the_rust_writers_config() raises:
    var golden = _read(String(_GOLDEN, "oci-action-config.golden.json"))
    assert_equal(_summarised(config_json(_action(False))), golden)


def test_a_job_given_the_fuse_device_is_the_rust_writers_config() raises:
    var golden = _read(String(_GOLDEN, "oci-action-config-fuse-device.golden.json"))
    assert_equal(_summarised(config_json(_action(True))), golden)


def test_a_host_job_is_the_rust_writers_config() raises:
    var golden = _read(String(_GOLDEN, "oci-host-config.golden.json"))
    assert_equal(config_json(_host()), golden)


def test_the_seccomp_entries_are_written_whole() raises:
    """The summary hides the entries, so their text is checked here: the
    resolved profile's 26 entries, each as `oci-spec` writes a syscall, are
    the fixture's own, read back as JSON."""
    var text = config_json(_action(False))
    var written = parse_json_value(text).get("linux").get("seccomp").get("syscalls")
    var fixture = parse_json_value(_read(_SYSCALLS))
    assert_equal(written.array_len(), 26)
    assert_equal(written.serialize(), fixture.serialize())


def main() raises:
    TestSuite.discover_tests[__functions_in_module()]().run()
