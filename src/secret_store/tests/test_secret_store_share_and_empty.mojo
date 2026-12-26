# =============================================================================
# test_secret_store_share_and_empty.mojo
# =============================================================================
# StaticSecretStore.share() and the empty secret:
#   * a shared handle reads the same script and the same running resolve count
#     as the handle it came from, in both directions;
#   * removing a ref that was never put is a no-op, and other refs still
#     resolve;
#   * an empty value resolves to a SecretValue that is empty, of length 0,
#     redacted as "SecretValue(<redacted:0B>)"; a non-empty one is not empty.
# =============================================================================

from std.testing import TestSuite, assert_equal, assert_false, assert_raises, assert_true

from secret_store.secret_value import SecretValue
from secret_store.secret_store import StaticSecretStore


def test_shared_handle_sees_the_script_and_the_count() raises:
    var a = StaticSecretStore()
    a.put(String("db"), String("pw"))
    var b = a.share()
    var v = b.resolve(String("db"))
    assert_equal(v.len(), 2)
    assert_equal(a.resolve_count(), 1)
    b.put(String("api"), String("token"))
    var w = a.resolve(String("api"))
    assert_equal(w.len(), 5)
    assert_equal(a.resolve_count(), 2)
    assert_equal(b.resolve_count(), 2)


def test_removing_an_absent_ref_is_a_noop() raises:
    var s = StaticSecretStore()
    s.put(String("kept"), String("abc"))
    s.remove(String("never-put"))
    var v = s.resolve(String("kept"))
    assert_equal(v.len(), 3)
    with assert_raises(contains="no secret for secret_ref never-put"):
        _ = s.resolve(String("never-put"))


def test_empty_value_is_empty_and_redacted() raises:
    var s = StaticSecretStore()
    s.put(String("blank"), String(""))
    var v = s.resolve(String("blank"))
    assert_true(v.is_empty())
    assert_equal(v.len(), 0)
    assert_equal(String(v), String("SecretValue(<redacted:0B>)"))
    var n = SecretValue.from_string(String("x"))
    assert_false(n.is_empty())


def main() raises:
    TestSuite.discover_tests[__functions_in_module()]().run()
