# =============================================================================
# hostkeeper_hook -- hostkeeper's update-hook contract, both sides: the
# hook's (which does not depend on the service a hook updates), the
# updater's, and the conformance harness.
# =============================================================================
#
#   * How a step ends: `Outcome` (exit 0, 1, 75, 76) and `Report`, the JSON
#     last line of its standard output, with the hook's own closed set of
#     reasons (`ReasonToken`, `is_reason_token`) (outcome.mojo, report.mojo).
#   * The steps by name: `Step` (the five of an update, and `UNINSTALL`,
#     `DRAIN`, `RESUME`, which the updater runs alone), `MaintenanceStep`,
#     `UnknownStep` (step.mojo).
#   * The ports a step acts through: the unit manager (`Units`, over
#     `systemctl` in `SystemUnits` and over `launchctl` in `LaunchUnits`),
#     time (`Clock`), the kill points (`Gate`) (ports.mojo,
#     launch_units.mojo), the release link (`Link`, `swap_link` and the
#     functions that say where a link leads) (link.mojo), and the programs a
#     port runs (`CommandRunner`) (runner.mojo).
#   * The locked state folder and its record: `Held` (open, lock, load,
#     save, set aside, delete), `peek`, the hook's `Document`, the checks of
#     the folder and the folders above it (`check_dir`, `check_ancestor`) and
#     `StateError` (state.mojo, state_dir.mojo).
#   * The bounds a step's waits are built from (timing.mojo) and the spelling
#     rule for a trusted path (`is_plain`, plain.mojo).
#   * The updater's side: its reading of the last line (`StepReport`, strict
#     and lenient, line.mojo), what it runs after each step (`next`,
#     `Context`, `Verdict`, `Phase`, next.mojo), the params file it writes
#     (`Params`, `Scalar`, the `*_KEY` names, params.mojo), and the exit
#     codes it reads (`Outcome.from_code`, `Outcome.from_exit`).
#   * The readers of what the unit managers print: `read_systemctl_show` and
#     `read_launchctl_print` (unit_text.mojo).
#   * The conformance harness a service's tests run its hook through: the
#     subpackage `hostkeeper_hook.conformance`, which is not re-exported here.
#
# The calls into the system go through one C shim, `_hook_shim.c`, called
# from `_ffi.mojo` only. Nothing here reads an environment variable.
#
# Deps: `clock` (the wall clock of `SystemClock`) and `json` (the string
# escapes of the last line and the record).
# =============================================================================

from hostkeeper_hook.launch_units import LAUNCHCTL, SETTLE_READS, LaunchUnits
from hostkeeper_hook.line import (
    REASON_LEASES_LIVE,
    REASON_PACKAGE_MANAGER_BUSY,
    LenientRead,
    LineError,
    LineErrorKind,
    StepReport,
)
from hostkeeper_hook.link import (
    Link,
    SystemLink,
    leads_to,
    points_at,
    read_link,
    real_path,
    resolved,
    same_dir,
    swap_link,
)
from hostkeeper_hook.next import (
    Context,
    Next,
    NextKind,
    Phase,
    Verdict,
    VerdictKind,
    next,
)
from hostkeeper_hook.os_error import OsError
from hostkeeper_hook.outcome import Outcome
from hostkeeper_hook.params import (
    AFTER_FORCE_KEY,
    ARTIFACT_DIGEST_KEY,
    DRAIN_DEADLINE_KEY,
    PREVIOUS_RELEASE_KEY,
    PREVIOUS_VERSION_KEY,
    PROMOTION_CEILING_KEY,
    RUN_ID_KEY,
    SERVICE_KEY,
    STAGED_RELEASE_KEY,
    TARGET_VERSION_KEY,
    Params,
    ParamsError,
    ParamsErrorKind,
    Scalar,
    ScalarKind,
)
from hostkeeper_hook.plain import is_plain
from hostkeeper_hook.ports import (
    SYSTEMCTL,
    Clock,
    Gate,
    NoGate,
    PortError,
    PortErrorKind,
    SystemClock,
    SystemUnits,
    UnitState,
    Units,
)
from hostkeeper_hook.report import (
    MAX_REASON_LEN,
    Class,
    ReasonToken,
    Report,
    is_reason_token,
)
from hostkeeper_hook.runner import (
    CommandRunner,
    RunFailed,
    Streams,
    reads_no_standard_error,
)
from hostkeeper_hook.state import Held, peek
from hostkeeper_hook.state_dir import (
    LOCK_FILE,
    RECORD_FILE,
    RECORD_MAX,
    TEMP_FILE,
    DirProblem,
    DirProblemKind,
    DirStat,
    Document,
    FdStat,
    StateError,
    StateErrorKind,
    StatFn,
    check_ancestor,
    check_dir,
    fd_stat,
)
from hostkeeper_hook.step import MaintenanceStep, Step, UnknownStep
from hostkeeper_hook.timing import (
    CUTOVER_MARGIN_SECS,
    POLL_SECS,
    PREPARE_MARGIN_SECS,
    ROLLBACK_MARGIN_SECS,
    START_WAIT_SECS,
    VERIFY_MARGIN_SECS,
)
from hostkeeper_hook.unit_text import (
    SYSTEMCTL_SHOW_PROPERTIES,
    JobState,
    JobStateKind,
    PrintedJob,
    ShownActive,
    ShownRestarts,
    ShownUnit,
    UnitTextError,
    UnitTextErrorKind,
    read_launchctl_print,
    read_systemctl_show,
)
