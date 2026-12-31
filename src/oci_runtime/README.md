# oci_runtime

The OCI runtime spec's `config.json` as typed values with a writer, and the
parts of a `crun` driver that need no process: the argument lists of its
commands, the state `crun state` prints, and how a `crun` process ended.
(komira's `oci` package is a registry client; this one is the runtime's
side.)

- `Spec` is a whole `config.json`: `oci_version`, `Root`, `hostname`,
  `Process` (`User`, arguments, environment, folder, `Capabilities`,
  `Rlimit`s, `no_new_privileges`, `oom_score_adj`), `Mount`s, `Linux`
  (`IdMapping`s, namespaces, the cgroup path, `Resources` with
  `DeviceRule`s, the pids limit and the `unified` cgroup files, `Device`s,
  `Seccomp` with its `Syscall`s and their `SeccompArg`s, masked and
  read-only paths) and the annotations. A field that is an `Optional` is
  left out of the file when it is `None`; an empty list or map that is
  given is written. `StringMap` holds the annotations and the `unified`
  files: each key once, in byte order.
- The spec's vocabularies are types: `NamespaceKind`, `RlimitKind`,
  `Capability`, `DeviceKind`, `SeccompAction`, `SeccompOperator`,
  `SeccompArch`. Each value writes the name `config.json` holds. The four
  that jobscheduler's Rust code reads by name, `Capability`,
  `SeccompAction`, `SeccompOperator` and `SeccompArch`, have `parse(name)`,
  which refuses a name the vocabulary does not hold (`UNKNOWN_NAME`).
  `Capability.every()` is every capability.
- `config_json(spec)` is the text of the file: the bytes jobscheduler's Rust
  writer (the `oci-spec` 0.7 crate through `serde_json`'s pretty form)
  writes for the same values. Every object's keys are in byte order, each
  capability set is written in name order with each capability once, two
  spaces indent a level, strings are escaped as `serde_json` escapes them,
  and the file ends in a newline.
- `Crun(root, log, debug)` holds the global options of one state folder
  (`--root`, `--debug`, `--log <file> --log-format json`), and its methods
  give the arguments of `create` and `run` (each with an optional
  `--pid-file`), `start`, `kill`, `delete --force` and `state` for a
  `ContainerId`, as jobscheduler's Rust driver runs `crun`. The program
  itself is not in the list. A path that is not absolute or holds a NUL
  byte (`BAD_PATH`) and an id `crun` would refuse or read as an option
  (`BAD_ID`) are refused.
- `parse_state(text)` reads what `crun state` printed into a
  `ContainerState`: its `pid` (a whole number of 0 or more, as the Rust
  driver reads it), and its `id`, `status` and `bundle` when they are
  strings. Other members are ignored. Text with no such pid is refused
  (`BAD_STATE`).
- `CrunExit.from_wait_status(status)` reads a `waitpid` status: the exit
  `code`, or the `signal` that ended the process. `shell_code()` is the
  status as a shell reports it: the code, else 128 plus the signal, else
  128.
- `OciRuntimeError` is what every refusal raises: its `kind` (an
  `OciRuntimeErrorKind`) and `message`. Writing a spec never fails.

The package starts no process and reads no file, clock or environment: the
caller writes `config.json` into the bundle folder and runs `crun` with the
argument lists.

## Examples

A container's `config.json`:

<!-- mojo-hidden from std.testing import assert_equal, assert_false, assert_true -->
```mojo
from oci_runtime import (
    Capabilities, Capability, Device, DeviceKind, DeviceRule, IdMapping,
    Linux, Mount, NamespaceKind, Process, Resources, Rlimit, RlimitKind,
    Root, Seccomp, SeccompAction, SeccompArch, SeccompArg, SeccompOperator,
    Spec, StringMap, Syscall, User, config_json,
)

var held: List[Capability] = [Capability.KILL, Capability.CHOWN]
var process = Process(
    user=User(1000, 1000),
    args=["/bin/tool", "--flag"],
    env=["PATH=/bin"],
    cwd="/work",
    capabilities=Capabilities(
        held.copy(), held.copy(), List[Capability](), held.copy(),
        List[Capability](),
    ),
    rlimits=[Rlimit(RlimitKind.NOFILE, 1024, 1024)],
    no_new_privileges=True,
    oom_score_adj=Optional[Int32](0),
    terminal=False,
)
var mounts: List[Mount] = [
    Mount("/proc", "proc", "proc", ["nosuid", "noexec", "nodev"]),
]
var files = StringMap()
files.set("memory.oom.group", "1")
var rules: List[DeviceRule] = [
    DeviceRule(allow=False, access="rwm"),
    DeviceRule(
        allow=True,
        access="rw",
        kind=Optional[DeviceKind](DeviceKind.CHAR),
        major=Optional[Int64](10),
        minor=Optional[Int64](229),
    ),
]
var nodes: List[Device] = [
    Device(
        path="/dev/fuse",
        kind=DeviceKind.CHAR,
        major=10,
        minor=229,
        file_mode=Optional[UInt32](0o666),
        uid=Optional[UInt32](0),
        gid=Optional[UInt32](0),
    ),
]
var args: List[SeccompArg] = [
    SeccompArg(index=0, value=0, op=SeccompOperator.EQ),
    SeccompArg(
        index=1,
        value=8,
        op=SeccompOperator.MASKED_EQ,
        value_two=Optional[UInt64](0xFF),
    ),
]
var calls: List[Syscall] = [
    Syscall(names=["read", "write"], action=SeccompAction.ALLOW),
    Syscall(
        names=["personality"],
        action=SeccompAction.ALLOW,
        args=Optional[List[SeccompArg]](args^),
    ),
    Syscall(
        names=["chroot"],
        action=SeccompAction.ERRNO,
        errno_ret=Optional[UInt32](1),
    ),
]
var uids: List[IdMapping] = [IdMapping(0, 100000, 65536)]
var gids: List[IdMapping] = [IdMapping(0, 200000, 65536)]
var linux = Linux(
    namespaces=[NamespaceKind.PID, NamespaceKind.MOUNT],
    cgroups_path="/actions/lease-1/ctr",
    masked_paths=["/proc/kcore"],
    readonly_paths=["/proc/sys"],
    uid_mappings=uids^,
    gid_mappings=gids^,
    resources=Resources(
        devices=rules^, pids_limit=Optional[Int64](100), unified=files^
    ),
    devices=nodes^,
    seccomp=Seccomp(
        default_action=SeccompAction.ERRNO,
        architectures=[SeccompArch.X86_64],
        syscalls=calls^,
        default_errno_ret=Optional[UInt32](38),
    ),
)
var notes = StringMap()
notes.set("org.example.job", "1")
var spec = Spec(
    oci_version="1.0.0",
    root=Root("/images/a/rootfs", True),
    process=process^,
    mounts=mounts^,
    linux=linux^,
    hostname=Optional[String]("localhost"),
    annotations=notes^,
)
var text = config_json(spec)
assert_true(text.startswith('{\n  "annotations": {\n    "org.example.job": "1"\n  },\n'))
assert_true(text.endswith('  "root": {\n    "path": "/images/a/rootfs",\n    "readonly": true\n  }\n}\n'))
# Each capability set in name order.
assert_true(text.find('"bounding": [\n        "CAP_CHOWN",\n        "CAP_KILL"\n      ]').or_else(-1) >= 0)
assert_true(text.find('"fileMode": 438,').or_else(-1) >= 0)
assert_true(text.find('"valueTwo": 255').or_else(-1) >= 0)
```

A map keeps each key once, in byte order, and the vocabularies read their
names:

<!-- mojo-hidden from std.testing import assert_equal, assert_false, assert_true -->
```mojo
from oci_runtime import (
    Capability, NamespaceKind, OciRuntimeErrorKind, SeccompAction,
    SeccompArch, SeccompOperator, StringMap,
)

var map = StringMap()
map.set("b", "1")
map.set("a", "2")
map.set("b", "3")
assert_equal(len(map), 2)
assert_equal(map.key_at(0), "a")
assert_equal(map.value_at(1), "3")
assert_equal(map.get("b").value(), "3")
assert_false(Bool(map.get("c")))

assert_equal(String(NamespaceKind.NETWORK), "network")
assert_true(Capability.parse("CAP_SYS_ADMIN") == Capability.SYS_ADMIN)
assert_true(SeccompAction.parse("SCMP_ACT_ERRNO") == SeccompAction.ERRNO)
assert_true(SeccompOperator.parse("SCMP_CMP_EQ") == SeccompOperator.EQ)
assert_true(SeccompArch.parse("SCMP_ARCH_X86_64") == SeccompArch.X86_64)
assert_equal(len(Capability.every()), 41)
try:
    _ = SeccompArch.parse("amd64")
except e:
    assert_true(e.kind == OciRuntimeErrorKind.UNKNOWN_NAME)
    assert_equal(String(e), "oci_runtime: 'amd64' is not a seccomp architecture")
```

Running a container with `crun`, reading its state and its end:

<!-- mojo-hidden from std.testing import assert_equal, assert_false, assert_true -->
```mojo
from oci_runtime import (
    ContainerId, ContainerState, Crun, CrunExit, OciRuntimeErrorKind,
    parse_state,
)

var crun = Crun("/leases/1/crun", Optional[String]("/leases/1/crun.log"))
var id = ContainerId("lease-1")
assert_equal(id.text(), "lease-1")
var create = crun.create(id, "/leases/1/bundle")
assert_equal(create[0], "--root")
assert_equal(create[len(create) - 1], "lease-1")
var start = crun.start(id)
assert_equal(start[len(start) - 2], "start")
var kill = crun.kill(id, 15)
assert_equal(kill[len(kill) - 1], "15")
var host = crun.run(id, "/leases/1/bundle", Optional[String]("/leases/1/crun.pid"))
assert_equal(host[len(host) - 2], "/leases/1/crun.pid")
var blocking = Crun("/leases/1/crun")
assert_equal(len(blocking.delete(id)), 5)
assert_equal(len(blocking.state(id)), 4)
var helper = Crun("/leases/1/state", debug=True)
assert_equal(helper.start(id)[2], "--debug")

var state: ContainerState = parse_state(
    '{"ociVersion": "1.0.0", "id": "lease-1", "pid": 4242, "status": "running", "bundle": "/leases/1/bundle"}'
)
assert_equal(state.pid, 4242)
assert_equal(state.id.value(), "lease-1")
assert_equal(state.status.value(), "running")
assert_equal(state.bundle.value(), "/leases/1/bundle")
try:
    _ = parse_state("{}")
except e:
    assert_true(e.kind == OciRuntimeErrorKind.BAD_STATE)

var exited = CrunExit.from_wait_status(3 << 8)
assert_equal(exited.code.value(), 3)
assert_equal(exited.shell_code(), 3)
var killed = CrunExit.from_wait_status(9)
assert_equal(killed.signal.value(), 9)
assert_equal(killed.shell_code(), 137)

try:
    _ = ContainerId("--all")
except e:
    assert_true(e.kind == OciRuntimeErrorKind.BAD_ID)
    assert_equal(String(e), "oci_runtime: '--all' is not a container id")
try:
    _ = Crun("crun")
except e:
    assert_true(e.kind == OciRuntimeErrorKind.BAD_PATH)
```

## Build files

This package is built with buildrules' `mojo_package` and packaged for mopm as `komira-ai/oci_runtime`, version 0.1.0 (`mopm.toml`). The library is `src/oci_runtime/`, its tests are `tests/`. It depends on json, a sibling directory (`[dependencies]` of `mopm.toml`), so the `.conda` of this package records `mojo-komira-ai.json >=0.1,<0.2` as a dependency and holds none of that package's files: installing `oci_runtime` installs it with it. The files that are not sources:

| file | what |
|---|---|
| `mopm.toml` | the mopm manifest: name, version, the Mojo version, the dependencies and where the library and its tests are |
| `mopm.lock` | the toolchain pins and the path dependencies (no registry is reached: every dependency is a sibling) |
| `mopm-toolchain.toml` | the exact mopm and Mojo versions the build uses |
| `coverage_held` | the coverage metrics this package holds at the 99% target, one per line (`line`, `branch`), read by the coverage gate |
| `buildrules.mojo.lock.bzl`, `buildrules.mojo.bzl` | written by `buildrules mojo sync` from the files above and from the manifests of the dependencies; `buildrules mojo check` fails when they are stale |

`:lib` is the library file and exists only once every test of `tests/` has passed. After any change to a source, a test, or a manifest of this package or of a dependency, run `buildrules mojo sync`, commit what it writes, and build `komira//src/oci_runtime:lib` on the farm. A test file that the sync has not listed is not run: run the sync after adding one.

`:conda` is buildrules' `mojo_conda` over `:lib`: the `.conda` of the mopm package (`mojo-komira-ai.oci_runtime-0.1.0-mojo1.3.0_0.conda`), which therefore exists only once the tests have passed. Publishing it (`mopm publish`) uploads, so it is a step of a CI job that takes that file, not a build action.

`:oci_runtime` is `:lib` as komira's Mojo rules take it (`mojo_adopted_library`). Its `deps` are the adopted target of each package in `[dependencies]`, and the rule refuses a list that is not the closure `:lib` was built from. It also compiles and runs the README's examples above (`[tests][readme]`) against `:lib`; the tests are not run again.
