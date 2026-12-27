# =============================================================================
# test_fixed_lane.mojo
# =============================================================================
#
# `FixedLane` (runtime/fixed_lane.mojo): a named lane of a fixed number of
# threads with one bounded queue, whose caller gives each call a deadline of
# its own clock. The cases:
#   * a lane has exactly N threads after M submissions, M > N: while N calls
#     hold every thread, the rest wait in the queue and no thread is added;
#     once they ran, the lane still has N;
#   * the agent's four lanes (js-create, js-remove, js-paths, js-lookups,
#     sizes 4, 4, 4, 80) each start with their own size, and a call on one
#     runs on a thread that carries that lane's name;
#   * a call past its deadline answers "late" on the manual clock while its
#     work still holds a thread; the lane keeps N threads and serves the next
#     call; the late work's answer, once it comes, is still handed over;
#   * a caller waiting on a call hears "late" when the manual clock reaches
#     the deadline, and "answered" when the work ran first;
#   * a full queue hands the work back unchanged and adds no thread;
#   * a call whose work raises answers "failed" with the error, and the
#     thread serves the next call;
#   * calls wait for a thread in the order they were asked;
#   * a lane whose threads hang does not delay another lane;
#   * a dropped lane runs the calls it queued before its threads end;
#   * fewer than one thread, a queue capacity that is not a power of two, and
#     a name longer than a thread name may be are refused by name.
#
# No case reads the time or asserts how long anything took: deadlines are on
# a `ManualClock`, and each wait for another thread's progress is a bounded
# loop (`_await`) that raises, naming what it waited for, instead of hanging.
# =============================================================================

from std.ffi import external_call
from std.memory import ArcPointer
from std.testing import TestSuite, assert_equal, assert_false, assert_true

from atomic_alias import AtomicI32, AtomicI64
from clock import Clock, ManualClock, MonotonicClock

from async_rt.runtime.fixed_lane import (
    FixedLane,
    LANE_ANSWERED,
    LANE_FAILED,
    LANE_LATE,
    LANE_SUBMIT_FULL,
    LANE_SUBMIT_OK,
    LANE_WAITING,
    LaneCall,
)
from async_rt.runtime.io_lane import IoWork
from async_rt.runtime.named_thread import (
    NamedThread,
    ThreadBody,
    current_thread_name,
)


# How many times a bounded wait yields before it gives up: far more than any
# handoff between two threads takes, so reaching it means the handoff broke.
comptime _SPIN_LIMIT = 100_000_000
comptime _NEVER = UInt64.MAX


def _yield():
    _ = external_call["sched_yield", Int32]()


struct _Counts(Movable):
    """What the works of one case share with the test: how many entered
    `run`, how many finished, the order they entered in, and the gate they
    wait at."""

    var entered: AtomicI64
    var finished: AtomicI64
    var order: AtomicI64  # the tags of the works, in the order they entered
    var gate: AtomicI32  # 1 once the test lets gated works finish

    def __init__(out self):
        self.entered = AtomicI64(Int64(0))
        self.finished = AtomicI64(Int64(0))
        self.order = AtomicI64(Int64(0))
        self.gate = AtomicI32(Int32(0))


def _await(counts: ArcPointer[_Counts], finished: Int64, what: String) raises:
    """Yields until `finished` works have finished; raises naming `what`
    after `_SPIN_LIMIT` yields."""
    for _ in range(_SPIN_LIMIT):
        if counts[].finished.load() >= finished:
            return
        _yield()
    raise Error("hang guard: " + what)


def _await_entered(
    counts: ArcPointer[_Counts], entered: Int64, what: String
) raises:
    """Yields until `entered` works have entered `run`; raises naming `what`
    after `_SPIN_LIMIT` yields."""
    for _ in range(_SPIN_LIMIT):
        if counts[].entered.load() >= entered:
            return
        _yield()
    raise Error("hang guard: " + what)


def _await_answer(
    call: LaneCall[_Gated], clock: ManualClock, what: String
) raises:
    """Yields until `call` polls as answered on `clock`; raises naming
    `what` after `_SPIN_LIMIT` yields."""
    for _ in range(_SPIN_LIMIT):
        if call.poll(clock.now_ns()) == LANE_ANSWERED:
            return
        _yield()
    raise Error("hang guard: " + what)


struct _Gated(IoWork):
    """Counts itself in, waits at the gate when `gated`, records its tag,
    names the thread it ran on, and raises when `fail` is set."""

    var counts: ArcPointer[_Counts]
    var tag: Int64
    var gated: Bool
    var fail: Bool
    var ran_on: String

    def __init__(
        out self,
        counts: ArcPointer[_Counts],
        tag: Int64,
        gated: Bool = False,
        fail: Bool = False,
    ):
        self.counts = counts
        self.tag = tag
        self.gated = gated
        self.fail = fail
        self.ran_on = String()

    def run(mut self) raises:
        _ = self.counts[].entered.fetch_add(Int64(1))
        # Each tag is one decimal digit: the order is read back as a number.
        var seen = self.counts[].order.load()
        while not self.counts[].order.compare_exchange(
            seen, seen * 10 + self.tag
        ):
            seen = self.counts[].order.load()
        self.ran_on = current_thread_name()
        if self.gated:
            var spins = 0
            while self.counts[].gate.load() == 0:
                spins += 1
                if spins >= _SPIN_LIMIT:
                    _ = self.counts[].finished.fetch_add(Int64(1))
                    raise Error("hang guard: the gate never opened")
                _yield()
        _ = self.counts[].finished.fetch_add(Int64(1))
        if self.fail:
            raise Error("disk gone")


def _submit(
    mut lane: FixedLane[_Gated], var work: _Gated, deadline_ns: UInt64
) raises -> LaneCall[_Gated]:
    var sub = lane.submit(work^, deadline_ns)
    assert_equal(sub.status, LANE_SUBMIT_OK)
    assert_true(sub.accepted())
    return sub.take_call()


def test_a_lane_has_exactly_n_threads_after_m_submissions() raises:
    """Four threads, twelve calls: while four gated calls hold every thread,
    the other eight wait in the queue, exactly four calls have entered, and
    the lane has four threads. Once the gate opens all twelve run, on those
    same four threads."""
    var counts = ArcPointer(_Counts())
    var lane = FixedLane[_Gated]("js-paths", threads=4, queue_capacity=16)
    assert_equal(lane.thread_count(), 4)
    for i in range(12):
        _ = _submit(lane, _Gated(counts, Int64(i % 10), gated=True), _NEVER)
    _await_entered(counts, Int64(4), "four calls to hold the four threads")
    assert_equal(counts[].entered.load(), Int64(4))
    assert_equal(lane.thread_count(), 4)
    counts[].gate.store(Int32(1))
    _await(counts, Int64(12), "all twelve calls to run")
    assert_equal(counts[].entered.load(), Int64(12))
    assert_equal(lane.thread_count(), 4)


def test_the_agents_four_lanes_start_with_their_own_sizes() raises:
    """The agent's lanes, as it makes them: each has the threads it was
    given, and a call on it runs on a thread named after the lane."""
    var counts = ArcPointer(_Counts())
    var create = FixedLane[_Gated]("js-create", threads=4, queue_capacity=16)
    var remove = FixedLane[_Gated]("js-remove", threads=4, queue_capacity=16)
    var paths = FixedLane[_Gated]("js-paths", threads=4, queue_capacity=16)
    var lookups = FixedLane[_Gated](
        "js-lookups", threads=80, queue_capacity=128
    )
    assert_equal(create.thread_count(), 4)
    assert_equal(remove.thread_count(), 4)
    assert_equal(paths.thread_count(), 4)
    assert_equal(lookups.thread_count(), 80)
    assert_equal(create.name(), "js-create")
    assert_equal(lookups.name(), "js-lookups")

    var on_create = _submit(create, _Gated(counts, Int64(1)), _NEVER)
    var on_lookups = _submit(lookups, _Gated(counts, Int64(2)), _NEVER)
    var clock = MonotonicClock()
    assert_equal(on_create.wait(clock), LANE_ANSWERED)
    assert_equal(on_lookups.wait(clock), LANE_ANSWERED)
    assert_equal(on_create.take_work().ran_on, "js-create")
    assert_equal(on_lookups.take_work().ran_on, "js-lookups")


def test_a_call_past_its_deadline_answers_late_and_the_lane_keeps_n_threads() raises:
    """A gated call with a deadline at 5000 ns of a manual clock: waiting at
    4999, late at 5000 while its work still holds a thread. The lane keeps
    its two threads and answers the next call on the other one. Once the gate
    opens, the late work's answer comes and is handed over."""
    var counts = ArcPointer(_Counts())
    var clock = ManualClock(start_ns=UInt64(1_000))
    var lane = FixedLane[_Gated]("js-create", threads=2, queue_capacity=4)
    var late = _submit(lane, _Gated(counts, Int64(7), gated=True), UInt64(5_000))
    assert_equal(late.deadline_ns(), UInt64(5_000))
    _await_entered(counts, Int64(1), "the gated call to take a thread")
    clock.advance_ns(UInt64(3_999))
    assert_equal(late.poll(clock.now_ns()), LANE_WAITING)
    clock.advance_ns(UInt64(1))
    assert_equal(late.poll(clock.now_ns()), LANE_LATE)
    assert_equal(late.wait(clock), LANE_LATE)  # its deadline passed: at once
    assert_equal(lane.thread_count(), 2)

    var next = _submit(lane, _Gated(counts, Int64(8)), _NEVER)
    assert_equal(next.wait(clock), LANE_ANSWERED)
    assert_equal(next.take_work().tag, Int64(8))
    assert_equal(lane.thread_count(), 2)

    counts[].gate.store(Int32(1))
    _await_answer(late, clock, "the late call to answer once the gate opened")
    assert_equal(late.take_work().tag, Int64(7))
    assert_equal(lane.thread_count(), 2)


struct _Reads(Movable):
    """How often a `_CountingClock` and its copies were read."""

    var n: AtomicI64

    def __init__(out self):
        self.n = AtomicI64(Int64(0))


struct _CountingClock(Clock, Copyable, Movable, Deinitable):
    """A manual clock that counts its readings, so the test can tell that a
    waiting caller is inside its wait and still looking at the time."""

    var manual: ManualClock
    var reads: ArcPointer[_Reads]

    def __init__(out self, start_ns: UInt64):
        self.manual = ManualClock(start_ns=start_ns)
        self.reads = ArcPointer(_Reads())

    def now_ns(self) -> UInt64:
        var now = self.manual.now_ns()
        _ = self.reads[].n.fetch_add(Int64(1))
        return now


struct _Caller(ThreadBody):
    """Waits on one lane call on a counting manual clock, on a thread of its
    own, and keeps what the wait answered."""

    var call: LaneCall[_Gated]
    var clock: _CountingClock
    var answer: UInt8
    var done: ArcPointer[_Counts]

    def __init__(
        out self,
        var call: LaneCall[_Gated],
        clock: _CountingClock,
        done: ArcPointer[_Counts],
    ):
        self.call = call^
        self.clock = clock.copy()
        self.answer = UInt8(255)
        self.done = done

    def run(mut self) raises:
        self.answer = self.call.wait(self.clock)
        _ = self.done[].finished.fetch_add(Int64(1))


def test_a_waiting_caller_hears_late_when_the_manual_clock_reaches_the_deadline() raises:
    """A caller waits, on a thread of its own, for a gated call due at 5000
    ns of a manual clock 10 ns short of it, so its waits are short and it
    reads the clock again and again. After ten readings it is still waiting;
    it hears "late" once the test moves the clock to the deadline."""
    var counts = ArcPointer(_Counts())
    var waited = ArcPointer(_Counts())
    var clock = _CountingClock(start_ns=UInt64(4_990))
    var lane = FixedLane[_Gated]("js-remove", threads=1, queue_capacity=2)
    var call = _submit(lane, _Gated(counts, Int64(1), gated=True), UInt64(5_000))
    _await_entered(counts, Int64(1), "the gated call to take the thread")
    var caller = NamedThread[_Caller](
        "js-test-caller", _Caller(call^, clock, waited)
    )
    for _ in range(_SPIN_LIMIT):
        if clock.reads[].n.load() >= Int64(10):
            break
        _yield()
    assert_true(
        clock.reads[].n.load() >= Int64(10),
        "hang guard: the caller never read its clock ten times",
    )
    assert_equal(waited[].finished.load(), Int64(0))
    clock.manual.advance_ns(UInt64(10))
    var body = caller.join()
    assert_equal(body.answer, LANE_LATE)
    counts[].gate.store(Int32(1))
    _await(counts, Int64(1), "the gated call to finish")


def test_a_waiting_caller_hears_answered_before_its_deadline() raises:
    """The work runs before the manual clock ever moves: the wait ends with
    "answered", the deadline an hour ahead."""
    var counts = ArcPointer(_Counts())
    var clock = ManualClock(start_ns=UInt64(0))
    var lane = FixedLane[_Gated]("js-remove", threads=1, queue_capacity=2)
    var call = _submit(lane, _Gated(counts, Int64(3)), UInt64(3_600_000_000_000))
    assert_equal(call.wait(clock), LANE_ANSWERED)
    assert_equal(clock.now_ns(), UInt64(0))
    assert_equal(call.take_work().tag, Int64(3))


def test_a_full_queue_hands_the_work_back_and_adds_no_thread() raises:
    """One thread held by a gated call and a queue of two filled: the next
    submission answers "full" with its work handed back unchanged, and the
    lane still has one thread. Once the gate opens the queued calls run."""
    var counts = ArcPointer(_Counts())
    var lane = FixedLane[_Gated]("js-paths", threads=1, queue_capacity=2)
    _ = _submit(lane, _Gated(counts, Int64(1), gated=True), _NEVER)
    _await_entered(counts, Int64(1), "the gated call to take the thread")
    _ = _submit(lane, _Gated(counts, Int64(2)), _NEVER)
    _ = _submit(lane, _Gated(counts, Int64(3)), _NEVER)
    var refused = lane.submit(_Gated(counts, Int64(4)), _NEVER)
    assert_equal(refused.status, LANE_SUBMIT_FULL)
    assert_false(refused.accepted())
    var back = refused.take_work()
    assert_equal(back.tag, Int64(4))
    assert_equal(back.ran_on, "")  # never ran
    var message = String()
    try:
        _ = refused.take_call()
    except e:
        message = String(e)
    assert_equal(
        message, "FixedLane js-paths: the queue was full; take the work back"
    )
    assert_equal(lane.thread_count(), 1)
    counts[].gate.store(Int32(1))
    _await(counts, Int64(3), "the queued calls to run")
    assert_equal(counts[].entered.load(), Int64(3))


def test_a_call_whose_work_raises_answers_failed_and_the_thread_serves_on() raises:
    """The work raises: the call answers "failed", taking its work raises the
    work's error, and the lane's one thread answers the next call."""
    var counts = ArcPointer(_Counts())
    var clock = MonotonicClock()
    var lane = FixedLane[_Gated]("js-create", threads=1, queue_capacity=2)
    var failed = _submit(lane, _Gated(counts, Int64(1), fail=True), _NEVER)
    assert_equal(failed.wait(clock), LANE_FAILED)
    assert_equal(failed.poll(clock.now_ns()), LANE_FAILED)
    var message = String()
    try:
        _ = failed.take_work()
    except e:
        message = String(e)
    assert_equal(message, "FixedLane js-create: disk gone")
    var next = _submit(lane, _Gated(counts, Int64(2)), _NEVER)
    assert_equal(next.wait(clock), LANE_ANSWERED)
    assert_equal(next.take_work().tag, Int64(2))
    assert_equal(lane.thread_count(), 1)


def test_taking_the_work_of_a_call_that_has_not_answered_is_refused() raises:
    """Before the work ran, `take_work` raises instead of handing back work
    that is still running; the work of a queued call is not handed back by
    its submission; once taken, the work cannot be taken again."""
    var counts = ArcPointer(_Counts())
    var lane = FixedLane[_Gated]("js-paths", threads=1, queue_capacity=2)
    var call = _submit(lane, _Gated(counts, Int64(1), gated=True), _NEVER)
    var early = String()
    try:
        _ = call.take_work()
    except e:
        early = String(e)
    assert_equal(early, "FixedLane js-paths: the call has not answered")
    var queued = lane.submit(_Gated(counts, Int64(2)), _NEVER)
    var no_work = String()
    try:
        _ = queued.take_work()
    except e:
        no_work = String(e)
    assert_equal(
        no_work, "FixedLane js-paths: the lane queued the work; wait on its call"
    )
    counts[].gate.store(Int32(1))
    assert_equal(call.wait(MonotonicClock()), LANE_ANSWERED)
    _ = call.take_work()
    var again = String()
    try:
        _ = call.take_work()
    except e:
        again = String(e)
    assert_equal(again, "FixedLane js-paths: the work was already taken")


def test_calls_wait_for_a_thread_in_the_order_they_were_asked() raises:
    """One thread held at the gate, then calls 2 to 5 queued: they run in
    the order they were asked."""
    var counts = ArcPointer(_Counts())
    var lane = FixedLane[_Gated]("js-paths", threads=1, queue_capacity=8)
    _ = _submit(lane, _Gated(counts, Int64(1), gated=True), _NEVER)
    _await_entered(counts, Int64(1), "the gated call to take the thread")
    for tag in range(2, 6):
        _ = _submit(lane, _Gated(counts, Int64(tag)), _NEVER)
    counts[].gate.store(Int32(1))
    _await(counts, Int64(5), "the five calls to run")
    assert_equal(counts[].order.load(), Int64(12345))


def test_a_lane_whose_threads_hang_does_not_delay_another_lane() raises:
    """Both threads of one lane are held at its gate; a call on a second
    lane still answers."""
    var held = ArcPointer(_Counts())
    var free = ArcPointer(_Counts())
    var hung = FixedLane[_Gated]("js-lookups", threads=2, queue_capacity=4)
    var other = FixedLane[_Gated]("js-create", threads=1, queue_capacity=2)
    _ = _submit(hung, _Gated(held, Int64(1), gated=True), _NEVER)
    _ = _submit(hung, _Gated(held, Int64(2), gated=True), _NEVER)
    _ = _submit(hung, _Gated(held, Int64(3), gated=True), _NEVER)
    _await_entered(held, Int64(2), "both threads of the hung lane to be held")
    var call = _submit(other, _Gated(free, Int64(4)), _NEVER)
    assert_equal(call.wait(MonotonicClock()), LANE_ANSWERED)
    assert_equal(held[].finished.load(), Int64(0))
    held[].gate.store(Int32(1))
    _await(held, Int64(3), "the hung lane's calls to run once released")


def test_a_dropped_lane_runs_the_calls_it_queued() raises:
    """Calls queued behind a gated one, then the lane dropped: once the gate
    opens every queued call still runs and answers."""
    var counts = ArcPointer(_Counts())
    var lane = FixedLane[_Gated]("js-remove", threads=1, queue_capacity=4)
    _ = _submit(lane, _Gated(counts, Int64(1), gated=True), _NEVER)
    _await_entered(counts, Int64(1), "the gated call to take the thread")
    var second = _submit(lane, _Gated(counts, Int64(2)), _NEVER)
    var third = _submit(lane, _Gated(counts, Int64(3)), _NEVER)
    _ = lane^
    counts[].gate.store(Int32(1))
    var clock = MonotonicClock()
    assert_equal(second.wait(clock), LANE_ANSWERED)
    assert_equal(third.wait(clock), LANE_ANSWERED)
    assert_equal(counts[].order.load(), Int64(123))


def test_a_lane_refuses_what_it_cannot_be() raises:
    """No threads, a queue capacity that is not a power of two, and a name a
    thread cannot carry are each refused, naming why."""
    var no_threads = String()
    try:
        _ = FixedLane[_Gated]("js-create", threads=0, queue_capacity=4)
    except e:
        no_threads = String(e)
    assert_equal(no_threads, "FixedLane js-create: threads must be at least 1, got 0")
    var odd_queue = String()
    try:
        _ = FixedLane[_Gated]("js-create", threads=1, queue_capacity=3)
    except e:
        odd_queue = String(e)
    assert_equal(
        odd_queue,
        "FixedLane js-create: queue_capacity must be a power of 2, got 3",
    )
    var long_name = String()
    try:
        _ = FixedLane[_Gated]("js-a-name-too-long", threads=1, queue_capacity=4)
    except e:
        long_name = String(e)
    assert_equal(
        long_name,
        "NamedThread js-a-name-too-long: a thread name is at most 15 bytes,"
        " got 18",
    )


def main() raises:
    TestSuite.discover_tests[__functions_in_module()]().run()
