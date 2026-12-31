# =============================================================================
# test_installable_hook_fire_and_drop — the installable hook primitive.
#
# Holds the behaviour of `installable_hook_home` + `ErasedHook`:
#   * the home keeps the context the caller consumed, readable through the
#     erased handle;
#   * `fire` runs the fire trampoline once per call with the handle and the
#     worker id it was given, and passes a raise through to the caller;
#   * `drop` runs the drop trampoline exactly once, which destroys the context;
#   * `_IdleHookSlot` (idle_hook) is the same type as `ErasedHook`.
# The contexts below are plain structs; the trampolines rebuild them from the
# erased handle the way a HIGH producer does.
# =============================================================================

from std.memory import ArcPointer, OwnedPointer
from std.testing import TestSuite, assert_equal, assert_raises

from async_rt.runtime.idle_hook import _IdleHookSlot
from async_rt.runtime.installable_hook import (
    ErasedHook,
    HookCtxPtr,
    installable_hook_home,
)


struct _Ctx(Movable, Deinitable):
    var hits: Int
    var last_wid: Int
    var token: ArcPointer[Int]

    def __init__(out self, var token: ArcPointer[Int]):
        self.hits = 0
        self.last_wid = -1
        self.token = token^


def _fire_count(ctx_raw: HookCtxPtr, worker_id: UInt16) raises -> None:
    # SAFETY: `ctx_raw` is the home `installable_hook_home` made for a `_Ctx`;
    # it stays live until the drop trampoline runs, after every fire.
    var typed = ctx_raw.unsafe_bitcast[_Ctx]()
    typed[].hits += 1
    typed[].last_wid = Int(worker_id)


def _fire_raise(ctx_raw: HookCtxPtr, worker_id: UInt16) raises -> None:
    raise Error("hook refused worker ", Int(worker_id))


def _drop_ctx(ctx_raw: HookCtxPtr):
    # SAFETY: `ctx_raw` is the home `installable_hook_home` made for a `_Ctx`;
    # this is the only owner that frees it, once.
    var owned = OwnedPointer[_Ctx](unsafe_from_raw_pointer=ctx_raw.unsafe_bitcast[_Ctx]())
    _ = owned^


def _hits_of(hook: ErasedHook) -> Int:
    # SAFETY: the home behind `hook.ctx_raw` is a live `_Ctx` in these tests.
    return hook.ctx_raw.unsafe_bitcast[_Ctx]()[].hits


def test_home_keeps_the_consumed_context() raises:
    var token = ArcPointer[Int](7)
    var ctx = _Ctx(token.copy())
    ctx.hits = 41
    ctx.last_wid = 3
    var raw = installable_hook_home(ctx^)
    # SAFETY: `raw` is the home just made for a `_Ctx`; read before the drop.
    var typed = raw.unsafe_bitcast[_Ctx]()
    assert_equal(typed[].hits, 41)
    assert_equal(typed[].last_wid, 3)
    assert_equal(typed[].token[], 7)
    var hook = ErasedHook(raw, _fire_count, _drop_ctx)
    hook.drop()


def test_fire_runs_trampoline_once_per_call_with_worker_id() raises:
    var token = ArcPointer[Int](0)
    var hook = ErasedHook(
        installable_hook_home(_Ctx(token.copy())), _fire_count, _drop_ctx
    )
    assert_equal(_hits_of(hook), 0)
    hook.fire(5)
    assert_equal(_hits_of(hook), 1)
    # SAFETY: live `_Ctx` home, as above.
    assert_equal(hook.ctx_raw.unsafe_bitcast[_Ctx]()[].last_wid, 5)
    hook.fire(65535)
    hook.fire(0)
    assert_equal(_hits_of(hook), 3)
    assert_equal(hook.ctx_raw.unsafe_bitcast[_Ctx]()[].last_wid, 0)
    hook.drop()


def test_fire_passes_the_trampoline_error_to_the_caller() raises:
    var token = ArcPointer[Int](0)
    var hook = ErasedHook(
        installable_hook_home(_Ctx(token.copy())), _fire_raise, _drop_ctx
    )
    with assert_raises(contains="hook refused worker 9"):
        hook.fire(9)
    assert_equal(_hits_of(hook), 0)
    hook.drop()


def test_drop_destroys_the_context_exactly_once() raises:
    var token = ArcPointer[Int](1)
    assert_equal(token.count(), 1)
    var hook = ErasedHook(
        installable_hook_home(_Ctx(token.copy())), _fire_count, _drop_ctx
    )
    # The home holds the second reference to the shared token.
    assert_equal(token.count(), 2)
    hook.fire(1)
    assert_equal(token.count(), 2)
    hook.drop()
    # The context destructor ran: its reference is gone.
    assert_equal(token.count(), 1)


def test_copies_of_a_hook_share_one_home() raises:
    var token = ArcPointer[Int](0)
    var hook = ErasedHook(
        installable_hook_home(_Ctx(token.copy())), _fire_count, _drop_ctx
    )
    var copy = hook
    copy.fire(2)
    hook.fire(3)
    assert_equal(_hits_of(hook), 2)
    assert_equal(_hits_of(copy), 2)
    assert_equal(token.count(), 2)
    hook.drop()
    assert_equal(token.count(), 1)


def test_idle_hook_slot_is_the_erased_hook() raises:
    var token = ArcPointer[Int](0)
    var slot: _IdleHookSlot = ErasedHook(
        installable_hook_home(_Ctx(token.copy())), _fire_count, _drop_ctx
    )
    slot.fire(4)
    assert_equal(_hits_of(slot), 1)
    slot.drop()
    assert_equal(token.count(), 1)


def main() raises:
    TestSuite.discover_tests[__functions_in_module()]().run()
