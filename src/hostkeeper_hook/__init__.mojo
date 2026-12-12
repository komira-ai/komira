# =============================================================================
# hostkeeper_hook -- the side of hostkeeper's update-hook contract that does
# not depend on the service a hook updates.
# =============================================================================
#
#   * How a step ends: `Outcome` (exit 0, 1, 75, 76) and `Report`, the JSON
#     last line of its standard output, with the hook's own closed set of
#     reasons (`ReasonToken`, `is_reason_token`) (outcome.mojo, report.mojo).
#   * The steps by name: `Step`, `MaintenanceStep`, `UnknownStep` (step.mojo).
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
#
# The calls into the system go through one C shim, `_hook_shim.c`, called
# from `_ffi.mojo` only. Nothing here reads an environment variable.
#
# Deps: `clock` (the wall clock of `SystemClock`) and `json` (the string
# escapes of the last line and the record).
# =============================================================================

from hostkeeper_hook.launch_units import LAUNCHCTL, SETTLE_READS, LaunchUnits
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
from hostkeeper_hook.os_error import OsError
from hostkeeper_hook.outcome import Outcome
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
