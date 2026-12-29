# =============================================================================
# hostkeeper_hook/conformance/drain.mojo -- check 9 of the harness, for a hook
# with `drain` and `resume` steps (`Conformance.with_drain`).
# =============================================================================
#
# Each run twice ends the same and changes nothing the second time; `resume`
# with no `drain` before it succeeds and changes nothing; `drain` then
# `resume` puts the service back, with no deadline and with one passed while
# no work is left; and a `drain` whose deadline has passed while work is in
# flight exits 75, cuts no work and leaves the service resumed.
#
# The deadline is a time the harness writes into the params file, never a
# wait: it is one second after the Unix epoch, a time the host's clock read
# long ago, so the deadline has passed whenever the hook reads its clock. The
# work is what the fake service puts in the world in `FakeService.start_work`;
# the harness reads it as the paths that call added or changed.
#
# The runs of the check are the methods `resume_without_drain`,
# `drain_then_resume`, `drain_past_deadline` and `drain_resume` of
# `Conformance` (harness.mojo: a method cannot live in another file); this
# file holds what they are made of: the names, the params file and the work a
# `drain` must leave alone.
# =============================================================================

from hostkeeper_hook.conformance.sandbox import Tree
from hostkeeper_hook.params import (
    DRAIN_DEADLINE_KEY,
    RUN_ID_KEY,
    SERVICE_KEY,
    Params,
    Scalar,
)

comptime DRAIN_PARAMS = "drain.toml"
"""The name of the params file of `drain` and `resume`, beside the update's."""

comptime DRAIN_SERVICE = "conformance"
"""The service the harness names in the params file of `drain` and
`resume`."""

comptime DRAIN_RUN_ID = "conformance-run"
"""The maintenance run the harness names in the params file of `drain` and
`resume`."""

comptime PASSED_DEADLINE: Int64 = 1
"""The deadline of a `drain` that has passed: one second after the Unix
epoch."""

comptime DEADLINE_SCENARIO = "drain=deadline"
"""The scenario of the passed deadline, as `Summary` lists it."""

comptime DRAIN_SCENARIO = "drain,resume"
"""The scenario of a `drain` and a `resume` with no work in flight."""


def _drain_params(table: Params, deadline: Optional[Int64]) -> Params:
    """The params of `drain` and `resume`: the fake's own `table`, the service
    and the run, and the deadline if there is one."""
    var params = table.copy()
    params.insert(SERVICE_KEY, Scalar.text(String(DRAIN_SERVICE)))
    params.insert(RUN_ID_KEY, Scalar.text(String(DRAIN_RUN_ID)))
    if deadline:
        params.insert(DRAIN_DEADLINE_KEY, Scalar.integer(deadline.value()))
    return params^


def _cut_work(idle: Tree, busy: Tree, after: Tree) -> List[String]:
    """The work a `drain` cut: the paths `start_work` added or changed (`busy`
    against `idle`) that `after` the `drain` does not hold as `busy` did."""
    var cut = List[String]()
    for i in range(len(busy.paths)):
        var path = busy.paths[i]
        var was = idle.get(path)
        if was and was.value() == busy.entries[i]:
            continue
        var now = after.get(path)
        if now and now.value() == busy.entries[i]:
            continue
        cut.append(path)
    return cut^
