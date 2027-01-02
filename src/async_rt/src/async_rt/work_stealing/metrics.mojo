# =============================================================================
# async_rt.work_stealing.metrics — the counters of the work-stealing runtime
# =============================================================================
# docs/design/work_stealing_runtime.md, "CPU share next to other processes":
# the runtime exports a snapshot of its counters, read with atomic loads, so
# a test can see starvation. They follow tokio's `RuntimeMetrics`.
#
# Each worker writes its own counters (`_WorkerCounters`) and nothing else
# writes them, so a worker adds with a load and a store, not a
# read-modify-write. `WorkStealingRuntime.metrics()` reads every counter with
# an atomic load: a snapshot taken while the workers run mixes counts from
# slightly different moments, and each count on its own is exact, except
# `steal_count`, which comes out low when another worker steals from the
# thief's ring while the thief counts its batch.
#
# The driver, registration and budget counters came with the shared reactor;
# the reactor's own are read from its atomics (shared_reactor.mojo). The
# blocking-pool counters came with the pool, and are read from its atomics
# (blocking_pool.mojo).
# =============================================================================

from std.bit import count_leading_zeros
from std.memory import (
    OwnedPointer,
)
from std.memory.alloc import unsafe_alloc

from atomic_alias import AtomicI64


# The buckets of the ready-wait histogram: bucket `i` counts waits of
# `[2^i, 2^(i+1))` nanoseconds, bucket 0 also counts a wait of 0, and the
# last bucket counts every wait from 2^39 ns (about nine minutes) up.
comptime READY_WAIT_BUCKETS: Int = 40


def ready_wait_bucket(wait_ns: UInt64) -> Int:
    """The histogram bucket of a ready wait of `wait_ns` nanoseconds:
    `floor(log2(wait_ns))`, 0 for 0 and 1, at most the last bucket."""
    if wait_ns < UInt64(2):
        return 0
    var bucket = 63 - Int(count_leading_zeros(wait_ns))
    return min(bucket, READY_WAIT_BUCKETS - 1)


@fieldwise_init
struct WorkerMetrics(Copyable, Movable):
    """One worker's counters, as a snapshot read them."""

    var budget_yields: Int
    """Steps that ended because the task ran out of budget: an operation of
    the step reported IO_YIELD."""
    var local_queue_depth: Int
    """Tasks waiting in the worker's ring and LIFO slot."""
    var steal_count: Int
    """Tasks this worker took from other workers' rings."""
    var steal_operations: Int
    """Steals by this worker that took any task."""
    var steal_rounds: Int
    """Passes of the worker's steal step that found nothing (with or
    without a look at the other rings: at most half of the workers search),
    counted in the steal step itself. The loop parks after one such pass, so
    on an idle runtime this equals `park_count`."""
    var park_count: Int
    """Times the worker parked."""
    var unpark_count: Int
    """Wakes that ended a park of this worker."""
    var steps: Int
    """Task steps the worker ran."""
    var busy_ns: Int
    """Nanoseconds the worker spent in task steps."""
    var ready_wait_ns: List[Int]
    """A histogram of the time from a task's wake to the start of its next
    step on this worker, `READY_WAIT_BUCKETS` buckets (`ready_wait_bucket`)."""


@fieldwise_init
struct WorkStealingMetrics(Copyable, Movable):
    """A snapshot of a `WorkStealingRuntime`'s counters."""

    var blocking_busy: Int
    """Blocking-pool threads running a job now."""
    var blocking_queue_depth: Int
    """Jobs waiting in the blocking queue."""
    var blocking_refused: Int
    """Jobs refused because the blocking queue was full."""
    var driver_events: Int
    """Events of registrations that driver polls returned (a wake of the
    driver is not one)."""
    var driver_polls: Int
    """Polls of the shared reactor: a worker's wait in the driver, its
    maintenance poll, or a `poll_completions`."""
    var workers: List[WorkerMetrics]
    """One entry per worker, in worker order."""
    var global_queue_depth: Int
    """Tasks waiting in the global queue."""
    var live_tasks: Int
    """Tasks spawned and not complete."""
    var spawn_refused: Int
    """Spawns refused because `max_tasks` tasks were alive."""
    var parked_workers: Int
    """Workers parked now (no wake is on its way to them)."""
    var registration_refused: Int
    """Registrations refused because the table was full."""
    var registrations: Int
    """Entries of the registration table in use."""
    var searching_peak: Int
    """The most workers that were searching for work at once."""


def _new_counter() -> OwnedPointer[AtomicI64]:
    var raw = unsafe_alloc[AtomicI64](1)
    # SAFETY: `raw` is a fresh allocation of one AtomicI64 that this function
    # alone holds; it is initialised once here and handed to the OwnedPointer,
    # which frees it.
    raw[] = AtomicI64(Int64(0))
    return OwnedPointer[AtomicI64](unsafe_from_raw_pointer=raw)


def _add(mut counter: AtomicI64, n: Int):
    """Add `n` to a counter that only the calling thread writes."""
    counter.store(counter.load() + Int64(n))


struct _WorkerCounters(Movable, Deinitable):
    """The counters one worker writes. Every size is fixed when it is made."""

    var budget_yields: OwnedPointer[AtomicI64]
    var steal_count: OwnedPointer[AtomicI64]
    var steal_operations: OwnedPointer[AtomicI64]
    var steal_rounds: OwnedPointer[AtomicI64]
    var park_count: OwnedPointer[AtomicI64]
    var unpark_count: OwnedPointer[AtomicI64]
    var steps: OwnedPointer[AtomicI64]
    var busy_ns: OwnedPointer[AtomicI64]
    var ready_wait: List[OwnedPointer[AtomicI64]]

    def __init__(out self):
        self.budget_yields = _new_counter()
        self.steal_count = _new_counter()
        self.steal_operations = _new_counter()
        self.steal_rounds = _new_counter()
        self.park_count = _new_counter()
        self.unpark_count = _new_counter()
        self.steps = _new_counter()
        self.busy_ns = _new_counter()
        self.ready_wait = List[OwnedPointer[AtomicI64]](
            capacity=READY_WAIT_BUCKETS
        )
        for _ in range(READY_WAIT_BUCKETS):
            self.ready_wait.append(_new_counter())

    def snapshot(self, local_queue_depth: Int) -> WorkerMetrics:
        var waits = List[Int](capacity=READY_WAIT_BUCKETS)
        for b in range(READY_WAIT_BUCKETS):
            waits.append(Int(self.ready_wait[b][].load()))
        return WorkerMetrics(
            budget_yields=Int(self.budget_yields[].load()),
            local_queue_depth=local_queue_depth,
            steal_count=Int(self.steal_count[].load()),
            steal_operations=Int(self.steal_operations[].load()),
            steal_rounds=Int(self.steal_rounds[].load()),
            park_count=Int(self.park_count[].load()),
            unpark_count=Int(self.unpark_count[].load()),
            steps=Int(self.steps[].load()),
            busy_ns=Int(self.busy_ns[].load()),
            ready_wait_ns=waits^,
        )
