# =============================================================================
# oci_runtime — the OCI runtime spec's `config.json`, and `crun`'s commands.
# =============================================================================
#
#   * `Spec` and its parts (`Root`, `Process`, `User`, `Capabilities`,
#     `Rlimit`, `Mount`, `Linux`, `IdMapping`, `Resources`, `DeviceRule`,
#     `Device`, `Seccomp`, `Syscall`, `SeccompArg`): a `config.json` as
#     typed values; an `Optional` left `None` is left out of the file
#     (spec.mojo). `StringMap` holds its text-to-text objects, the
#     annotations and the `unified` cgroup files, in key order (map.mojo).
#   * The names of the spec's vocabularies: `NamespaceKind`, `RlimitKind`,
#     `Capability`, `DeviceKind`, `SeccompAction`, `SeccompOperator`,
#     `SeccompArch`; each writes its name, and the four the Rust code reads by
#     name (`Capability` and the seccomp three) have `parse(name)`, which
#     refuses a name the vocabulary does not hold (kinds.mojo).
#   * `config_json(spec)`: the text of `config.json`, the bytes
#     jobscheduler's Rust writer writes for the same values (write.mojo).
#   * `Crun(root, log, debug)` and `ContainerId`: the argument lists of
#     `crun`'s create, run, start, kill, delete and state (crun.mojo).
#   * `parse_state(text)` and `ContainerState`: what `crun state` prints
#     (state.mojo).
#   * `CrunExit`: how a `crun` process ended, from its wait status, and the
#     status a shell reports for it (exit.mojo).
#   * `OciRuntimeError`, `OciRuntimeErrorKind`: what every refusal raises
#     (error.mojo).
#
# No process is started and no file, clock or environment is read: the
# caller writes `config.json` into the bundle and runs `crun` with the
# argument lists.
#
# Deps: json.
# =============================================================================

from oci_runtime.crun import ContainerId, Crun
from oci_runtime.error import OciRuntimeError, OciRuntimeErrorKind
from oci_runtime.exit import CrunExit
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
from oci_runtime.spec import (
    Capabilities,
    Device,
    DeviceRule,
    IdMapping,
    Linux,
    Mount,
    Process,
    Resources,
    Rlimit,
    Root,
    Seccomp,
    SeccompArg,
    Spec,
    Syscall,
    User,
)
from oci_runtime.state import ContainerState, parse_state
from oci_runtime.write import config_json
