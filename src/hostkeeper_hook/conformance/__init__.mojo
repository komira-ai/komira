# =============================================================================
# hostkeeper_hook.conformance -- the harness that runs a service's real
# update hook against a fake service and checks that it keeps the contract.
# =============================================================================
#
#   * `check` (and `Conformance`, whose methods are the checks one by one):
#     the nine checks of harness.mojo's header, over the hook (`HookCommand`),
#     the fake service (`FakeService`) and the way a step is run
#     (`HookRunner`), in sandboxes (`Sandbox`) made under a directory of the
#     caller's. They report what they ran (`Summary`, `Trace`, `Scenarios`) or
#     refuse the hook with a `Violation`.
#   * `Allowances`, `LapsingCordon`, `NO_PREVIOUS_RELEASE`: the three
#     behaviours a hook may declare for safety (allow.mojo).
#   * `snapshot`, `changes`, `Tree`, `Entry`: reading a
#     directory and comparing two moments (sandbox.mojo); `GATE_DIR_VAR`,
#     `KILL_AT_VAR`, `PARKED`, `COUNT_FILE`: the kill-point protocol between
#     the harness and a hook.
#   * Check 9's names and params file (drain.mojo).
#
# The package has no runner of the machine's, so a test gives the `HookRunner`
# that starts its hook. The example hook of the package's own tests
# (`_example.mojo`, with `_example_hook.mojo` and `_example_io.mojo`) is
# private and runs in process.
# =============================================================================

from hostkeeper_hook.conformance.allow import (
    NO_PREVIOUS_RELEASE,
    Allowances,
    LapsingCordon,
    TreePair,
)
from hostkeeper_hook.conformance.drain import (
    DEADLINE_SCENARIO,
    DRAIN_PARAMS,
    DRAIN_RUN_ID,
    DRAIN_SCENARIO,
    DRAIN_SERVICE,
    PASSED_DEADLINE,
)
from hostkeeper_hook.conformance.harness import (
    ARTIFACT_DIGEST,
    CEILING_SECS,
    PREVIOUS_VERSION,
    PROBE_KEY,
    RETRIES,
    TARGET_VERSION,
    Conformance,
    check,
)
from hostkeeper_hook.conformance.sandbox import (
    COUNT_FILE,
    GATE_DIR_VAR,
    KILL_AT_VAR,
    PARKED,
    Entry,
    EntryKind,
    Sandbox,
    Tree,
    changes,
    snapshot,
)
from hostkeeper_hook.conformance.types import (
    FakeService,
    Fault,
    HookCommand,
    HookRunner,
    Injection,
    Scenarios,
    StepRun,
    Summary,
    Trace,
)
from hostkeeper_hook.conformance.violation import (
    Violation,
    ViolationKind,
)
