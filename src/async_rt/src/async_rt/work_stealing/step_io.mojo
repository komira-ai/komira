# =============================================================================
# async_rt.work_stealing.step_io — what a worker hands to each step
# =============================================================================
# docs/design/work_stealing_runtime.md, "The cooperative budget": a task gets
# 128 units each time a worker starts its step, and each runtime operation
# that finds its resource ready spends one. When the units run out, the next
# such operation does not run: it reports "yield", and the step must return
# YIELDED. The budget lives in the worker, not in a thread-local: the worker
# owns one `StepIo`, refills it before each step, and passes it to the step.
#
# A `StepIo` also names the task that runs, so that an operation that parks
# (`Registration.park_read` in shared_reactor.mojo) can leave the task in a
# waiter field of the registration table. The name is the task's waiter
# token: its slot in the runtime's task table and the slot's generation
# (task_slots.mojo). A `StepIo` made outside a runtime names no task, and a
# park through it leaves no waiter.
# =============================================================================


# The units a step starts with (tokio's `Budget::initial()`).
comptime COOP_BUDGET: Int = 128


struct StepIo(Movable):
    """The budget of the step that runs now, and the task that runs it."""

    var _budget: Int
    var _waiter: UInt64
    var _ran_out: Bool

    def __init__(out self):
        """A full budget, and no task: for a step run by hand, outside a
        runtime (`Notified.run`)."""
        self._budget = COOP_BUDGET
        self._waiter = UInt64(0)
        self._ran_out = False

    def budget(self) -> Int:
        """The units left in this step."""
        return self._budget

    def _begin(mut self, waiter: UInt64):
        """Refill the budget for a new step of the task whose waiter token is
        `waiter`."""
        self._budget = COOP_BUDGET
        self._waiter = waiter
        self._ran_out = False

    def _may_proceed(mut self) -> Bool:
        """Whether an operation may run: False when the budget is spent, and
        the step is then recorded as one that ran out."""
        if self._budget > 0:
            return True
        self._ran_out = True
        return False

    def _spend(mut self):
        """An operation found its resource ready: one unit is gone."""
        if self._budget > 0:
            self._budget -= 1
