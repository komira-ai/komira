# =============================================================================
# test_named_thread.mojo
# =============================================================================
#
# `NamedThread` (runtime/named_thread.mojo): a long-lived thread that carries
# a name and is joined. The cases:
#   * the thread runs under its name, which the system reports for it, and
#     `join` hands the body back as `run` left it;
#   * the thread runs until its body returns: `join` waits for it, however
#     long the body waits on the test first;
#   * a body that raises: `join` raises its error, naming the thread;
#   * a second `join` is refused;
#   * a name longer than the system keeps (15 bytes) is refused by name, and
#     a name of exactly 15 bytes is kept whole;
#   * a handle dropped without `join` leaves the thread running to its end;
#   * the cell the handle and the thread share has two references while the
#     body runs and one, the handle's, once `join` returned, for every one of
#     many threads started in a row;
#   * threads whose handles were dropped release the cell, and the body in
#     it, when they end.
#
# No case reads the time: each wait for the other thread is a bounded loop
# that raises, naming what it waited for, instead of hanging.
# =============================================================================

from std.ffi import external_call
from std.memory import ArcPointer
from std.testing import TestSuite, assert_equal

from atomic_alias import AtomicI32

from async_rt.runtime.named_thread import (
    NamedThread,
    ThreadBody,
    current_thread_name,
)


comptime _SPIN_LIMIT = 100_000_000
comptime _STARTS_IN_A_ROW = 64


def _yield():
    _ = external_call["sched_yield", Int32]()


struct _Flags(Movable):
    """What a body and the test share: the step the body reached and the
    gate it waits at."""

    var step: AtomicI32
    var gate: AtomicI32

    def __init__(out self):
        self.step = AtomicI32(Int32(0))
        self.gate = AtomicI32(Int32(0))


def _await_step(flags: ArcPointer[_Flags], step: Int32, what: String) raises:
    for _ in range(_SPIN_LIMIT):
        if flags[].step.load() >= step:
            return
        _yield()
    raise Error("hang guard: " + what)


struct _Body(ThreadBody):
    """Reads the name of the thread it runs on, then (when `gated`) waits at
    the gate, then raises when `fail` is set."""

    var flags: ArcPointer[_Flags]
    var gated: Bool
    var fail: Bool
    var seen_name: String

    def __init__(
        out self,
        flags: ArcPointer[_Flags],
        gated: Bool = False,
        fail: Bool = False,
    ):
        self.flags = flags
        self.gated = gated
        self.fail = fail
        self.seen_name = String()

    def run(mut self) raises:
        self.seen_name = current_thread_name()
        self.flags[].step.store(Int32(1))
        if self.gated:
            var spins = 0
            while self.flags[].gate.load() == 0:
                spins += 1
                if spins >= _SPIN_LIMIT:
                    raise Error("hang guard: the gate never opened")
                _yield()
        self.flags[].step.store(Int32(2))
        if self.fail:
            raise Error("lifecycle stopped")


def test_the_thread_runs_under_its_name_and_join_hands_the_body_back() raises:
    var flags = ArcPointer(_Flags())
    var thread = NamedThread[_Body]("js-lifecycle", _Body(flags))
    assert_equal(thread.name(), "js-lifecycle")
    var body = thread.join()
    assert_equal(body.seen_name, "js-lifecycle")
    assert_equal(flags[].step.load(), Int32(2))


def test_join_waits_for_the_body_to_return() raises:
    """The body waits at the gate; the test sees it inside `run`, opens the
    gate, and `join` returns only after the body's last step."""
    var flags = ArcPointer(_Flags())
    var thread = NamedThread[_Body]("js-lifecycle", _Body(flags, gated=True))
    _await_step(flags, Int32(1), "the body to start")
    assert_equal(flags[].step.load(), Int32(1))
    flags[].gate.store(Int32(1))
    _ = thread.join()
    assert_equal(flags[].step.load(), Int32(2))


def test_join_raises_the_error_of_a_body_that_raised() raises:
    var flags = ArcPointer(_Flags())
    var thread = NamedThread[_Body]("js-lifecycle", _Body(flags, fail=True))
    var message = String()
    try:
        _ = thread.join()
    except e:
        message = String(e)
    assert_equal(message, "NamedThread js-lifecycle: lifecycle stopped")


def test_a_second_join_is_refused() raises:
    var flags = ArcPointer(_Flags())
    var thread = NamedThread[_Body]("js-lifecycle", _Body(flags))
    _ = thread.join()
    var message = String()
    try:
        _ = thread.join()
    except e:
        message = String(e)
    assert_equal(message, "NamedThread js-lifecycle: already joined")


def test_a_name_longer_than_15_bytes_is_refused_and_15_is_kept_whole() raises:
    var flags = ArcPointer(_Flags())
    var message = String()
    try:
        _ = NamedThread[_Body]("js-lifecycle-wkr", _Body(flags))
    except e:
        message = String(e)
    assert_equal(
        message,
        "NamedThread js-lifecycle-wkr: a thread name is at most 15 bytes,"
        " got 16",
    )
    assert_equal(flags[].step.load(), Int32(0))  # nothing ran
    var thread = NamedThread[_Body]("js-lifecycle-wk", _Body(flags))
    assert_equal(thread.join().seen_name, "js-lifecycle-wk")


def test_a_handle_dropped_without_join_leaves_the_thread_running() raises:
    """The handle goes while the body waits at the gate; the body still
    reaches its last step once the gate opens."""
    var flags = ArcPointer(_Flags())
    var thread = NamedThread[_Body]("js-detached", _Body(flags, gated=True))
    _await_step(flags, Int32(1), "the body to start")
    _ = thread^
    flags[].gate.store(Int32(1))
    _await_step(flags, Int32(2), "the dropped thread's body to finish")
    assert_equal(flags[].step.load(), Int32(2))


def test_the_thread_lets_go_of_the_cell_when_it_ends() raises:
    """While the body waits at the gate both the handle and the thread hold
    the cell; after `join`, only the handle does, start after start."""
    var flags = ArcPointer(_Flags())
    var thread = NamedThread[_Body]("js-cell", _Body(flags, gated=True))
    _await_step(flags, Int32(1), "the body to start")
    assert_equal(thread._cell_references(), UInt64(2))
    flags[].gate.store(Int32(1))
    _ = thread.join()
    assert_equal(thread._cell_references(), UInt64(1))
    for _ in range(_STARTS_IN_A_ROW):
        var next = NamedThread[_Body]("js-cell", _Body(flags))
        _ = next.join()
        assert_equal(next._cell_references(), UInt64(1))
    assert_equal(flags.count(), UInt64(1))


def test_dropped_threads_free_the_cell_and_its_body_when_they_end() raises:
    """Each body holds a reference to `flags`; it is let go of only when the
    cell holding the body is freed, by the thread, once the handle is gone."""
    var flags = ArcPointer(_Flags())
    for _ in range(_STARTS_IN_A_ROW):
        _ = NamedThread[_Body]("js-dropped", _Body(flags))
    for _ in range(_SPIN_LIMIT):
        if flags.count() == UInt64(1):
            break
        _yield()
    assert_equal(flags.count(), UInt64(1))


def main() raises:
    TestSuite.discover_tests[__functions_in_module()]().run()
