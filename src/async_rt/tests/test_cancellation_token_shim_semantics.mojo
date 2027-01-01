# =============================================================================
# test_cancellation_token_shim_semantics.mojo
# =============================================================================
# Behaviour of CancellationToken as reached through the
# async_rt.cancellation.token re-export: a fresh token is live, cancel is
# sticky and keeps the first reason, cancellation cascades from parent to
# child but never from child to parent, clones share state, and a never()
# token ignores cancel.
# =============================================================================

from std.testing import TestSuite, assert_equal, assert_false, assert_true

from async_rt.cancellation.token import CancellationToken


def test_new_token_is_live_with_empty_reason() raises:
    var t = CancellationToken.new()
    assert_false(t.is_cancelled())
    assert_equal(t.reason(), String(""))


def test_cancel_sets_flag_and_reason() raises:
    var t = CancellationToken.new()
    t.cancel(String("deadline"))
    assert_true(t.is_cancelled())
    assert_equal(t.reason(), String("deadline"))


def test_second_cancel_keeps_first_reason() raises:
    var t = CancellationToken.new()
    t.cancel(String("first"))
    t.cancel(String("second"))
    assert_true(t.is_cancelled())
    assert_equal(t.reason(), String("first"))


def test_parent_cancel_cascades_to_child_with_parent_reason() raises:
    var parent = CancellationToken.new()
    var child = parent.child()
    assert_false(child.is_cancelled())
    parent.cancel(String("query done"))
    assert_true(child.is_cancelled())
    assert_equal(child.reason(), String("query done"))


def test_child_cancel_does_not_reach_parent() raises:
    var parent = CancellationToken.new()
    var child = parent.child()
    child.cancel(String("child only"))
    assert_true(child.is_cancelled())
    assert_false(parent.is_cancelled())
    assert_equal(parent.reason(), String(""))


def test_outermost_reason_wins_when_both_cancelled() raises:
    var parent = CancellationToken.new()
    var child = parent.child()
    child.cancel(String("inner"))
    parent.cancel(String("outer"))
    assert_equal(child.reason(), String("outer"))


def test_grandchild_observes_root_cancel() raises:
    var root = CancellationToken.new()
    var mid = root.child()
    var leaf = mid.child()
    assert_false(leaf.is_cancelled())
    root.cancel(String("stop"))
    assert_true(mid.is_cancelled())
    assert_true(leaf.is_cancelled())


def test_clone_shares_cancellation_in_both_directions() raises:
    var a = CancellationToken.new()
    var b = a.clone()
    assert_false(b.is_cancelled())
    a.cancel(String("via a"))
    assert_true(b.is_cancelled())
    assert_equal(b.reason(), String("via a"))

    var c = CancellationToken.new()
    var d = c.clone()
    d.cancel(String("via d"))
    assert_true(c.is_cancelled())


def test_never_token_ignores_cancel() raises:
    var t = CancellationToken.never()
    t.cancel(String("ignored"))
    assert_false(t.is_cancelled())
    assert_equal(t.reason(), String(""))


def test_child_of_never_token_can_be_cancelled_alone() raises:
    var n = CancellationToken.never()
    var child = n.child()
    child.cancel(String("own"))
    assert_true(child.is_cancelled())
    assert_false(n.is_cancelled())


def main() raises:
    TestSuite.discover_tests[__functions_in_module()]().run()
