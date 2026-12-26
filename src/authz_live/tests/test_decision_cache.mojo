# =============================================================================
# test_decision_cache.mojo: `AuthzDecisionCache`. The key (each part keeps
#   one allow from answering another question), the window closed at both
#   ends, the clamp to the credential's `exp` (which only ever shortens),
#   allows only, and the two bounds, where eviction can cost a round trip and
#   never produce an allow.
# =============================================================================
#
# Every instant is an argument; nothing reads a clock. NEVER is a credential
# `exp` a century out, so a test outside the clamp measures the 300 s
# lifetime alone, and the lifetime tests show a large `exp` does not widen
# the window. Resource type ordinals are arbitrary: the cache never reads
# one.
# =============================================================================

from std.testing import TestSuite, assert_equal, assert_false, assert_true

from authz_live import (
    AUTHZ_DECISION_CACHE_MAX_CREDENTIALS,
    AUTHZ_DECISION_CACHE_MAX_ENTRIES_PER_CREDENTIAL,
    AUTHZ_DECISION_CACHE_TTL_S,
    AuthzCheckRequest,
    AuthzDecisionCache,
    credential_fingerprint,
)
from uuid import Uuid
from uuid.uuid import from_hyphenated


comptime T0: Int64 = 1800000000
comptime NEVER: Int64 = T0 + 3_153_600_000
comptime TYPE_A = 3
comptime TYPE_B = 4
comptime SCOPE = "0190ab1c-3d4e-7f80-8a1b-2c3d4e5f6202"


def _res(n: Int) raises -> Uuid:
    """A distinct resource id per `n`."""
    var d = String(n)
    while d.byte_length() < 12:
        d = String("0") + d.copy()
    return from_hyphenated(String("00000000-0000-4000-8000-") + d)


def _q(
    n: Int = 1,
    action: String = "write",
    resource_type: Int = TYPE_A,
    scope: Optional[Uuid] = Optional[Uuid](),
) raises -> AuthzCheckRequest:
    return AuthzCheckRequest(
        resource_type=resource_type,
        resource_id=_res(n),
        action=action,
        scope=scope,
    )


def _fp(tag: String) -> String:
    return credential_fingerprint(tag)


def test_the_exact_key_hits() raises:
    var c = AuthzDecisionCache()
    c.record_allow(_fp("u1"), _q(), T0, NEVER)
    assert_true(c.allowed_at(_fp("u1"), _q(), T0))
    assert_equal(c.entry_count_for(_fp("u1"), T0), 1)


def test_an_allow_for_one_action_is_not_an_allow_for_another() raises:
    var c = AuthzDecisionCache()
    c.record_allow(_fp("u1"), _q(1, "write"), T0, NEVER)
    assert_false(c.allowed_at(_fp("u1"), _q(1, "read"), T0))
    assert_false(c.allowed_at(_fp("u1"), _q(1, "delete"), T0))


def test_an_allow_on_one_resource_is_not_an_allow_on_another() raises:
    var c = AuthzDecisionCache()
    c.record_allow(_fp("u1"), _q(1), T0, NEVER)
    assert_false(c.allowed_at(_fp("u1"), _q(2), T0))


def test_the_resource_type_is_part_of_the_key() raises:
    # Two types may share an id.
    var c = AuthzDecisionCache()
    c.record_allow(_fp("u1"), _q(1, "write", TYPE_A), T0, NEVER)
    assert_false(c.allowed_at(_fp("u1"), _q(1, "write", TYPE_B), T0))


def test_an_allow_inside_a_scope_is_not_an_allow_outside_it() raises:
    var c = AuthzDecisionCache()
    var scoped = _q(1, "write", TYPE_A, Optional[Uuid](from_hyphenated(SCOPE)))
    c.record_allow(_fp("u1"), scoped, T0, NEVER)
    assert_false(c.allowed_at(_fp("u1"), _q(1), T0))
    var elsewhere = _q(1, "write", TYPE_A, Optional[Uuid](_res(9)))
    assert_false(c.allowed_at(_fp("u1"), elsewhere, T0))
    assert_true(c.allowed_at(_fp("u1"), scoped, T0))


def test_another_credential_never_hits_the_allow() raises:
    # The key is the credential's bytes, not a principal it claims.
    var c = AuthzDecisionCache()
    c.record_allow(_fp("alice"), _q(), T0, NEVER)
    assert_false(c.allowed_at(_fp("forged"), _q(), T0))
    assert_true(c.allowed_at(_fp("alice"), _q(), T0))


def test_the_entry_dies_exactly_at_300_seconds() raises:
    assert_equal(AUTHZ_DECISION_CACHE_TTL_S, Int64(300))
    var c = AuthzDecisionCache()
    c.record_allow(_fp("u1"), _q(), T0, NEVER)
    assert_true(c.allowed_at(_fp("u1"), _q(), T0 + 299))
    assert_false(c.allowed_at(_fp("u1"), _q(), T0 + 300))
    assert_equal(c.entry_count_for(_fp("u1"), T0 + 300), 0)
    assert_false(c.allowed_at(_fp("u1"), _q(), T0 + 30000))


def test_a_clock_stepped_back_declines_the_entry_and_keeps_it() raises:
    # now < recorded_at is not served (an exp-only check would serve it), and
    # not deleted: at the right time again it is served.
    var c = AuthzDecisionCache()
    c.record_allow(_fp("u1"), _q(), T0, NEVER)
    assert_false(c.allowed_at(_fp("u1"), _q(), T0 - 1))
    assert_false(c.allowed_at(_fp("u1"), _q(), T0 - 100000))
    assert_equal(c.entry_count_for(_fp("u1"), T0 - 1), 0)
    assert_true(c.allowed_at(_fp("u1"), _q(), T0))


def test_recording_again_restarts_the_window_one_lifetime_wide() raises:
    var c = AuthzDecisionCache()
    c.record_allow(_fp("u1"), _q(), T0, NEVER)
    c.record_allow(_fp("u1"), _q(), T0 + 100, NEVER)
    # One entry, not two whose windows would add up.
    assert_equal(c.entry_count_for(_fp("u1"), T0 + 100), 1)
    assert_false(c.allowed_at(_fp("u1"), _q(), T0 + 99))
    assert_true(c.allowed_at(_fp("u1"), _q(), T0 + 399))
    assert_false(c.allowed_at(_fp("u1"), _q(), T0 + 400))


def test_the_window_ends_at_the_credential_exp_when_that_is_sooner() raises:
    var c = AuthzDecisionCache()
    c.record_allow(_fp("u1"), _q(), T0, T0 + 1)
    assert_true(c.allowed_at(_fp("u1"), _q(), T0))
    assert_false(c.allowed_at(_fp("u1"), _q(), T0 + 1))
    assert_equal(c.entry_count_for(_fp("u1"), T0 + 1), 0)


def test_a_far_credential_exp_never_lengthens_the_window() raises:
    var c = AuthzDecisionCache()
    c.record_allow(_fp("u1"), _q(), T0, Int64.MAX)
    assert_true(c.allowed_at(_fp("u1"), _q(), T0 + 299))
    assert_false(c.allowed_at(_fp("u1"), _q(), T0 + 300))


def test_an_allow_for_an_expired_credential_writes_nothing() raises:
    var c = AuthzDecisionCache()
    c.record_allow(_fp("u1"), _q(), T0, T0)
    assert_false(c.allowed_at(_fp("u1"), _q(), T0))
    # No bucket either: a stream of dead allows takes no slot.
    assert_equal(c.bucket_count(), 0)
    c.record_allow(_fp("u2"), _q(), T0, T0 - 5000)
    assert_equal(c.bucket_count(), 0)


def test_recording_again_with_one_token_never_passes_its_exp() raises:
    var c = AuthzDecisionCache()
    c.record_allow(_fp("u1"), _q(), T0, T0 + 100)
    c.record_allow(_fp("u1"), _q(), T0 + 50, T0 + 100)
    assert_true(c.allowed_at(_fp("u1"), _q(), T0 + 99))
    assert_false(c.allowed_at(_fp("u1"), _q(), T0 + 100))


def test_an_empty_cache_says_no_and_a_miss_writes_nothing() raises:
    var c = AuthzDecisionCache()
    assert_false(c.allowed_at(_fp("u1"), _q(), T0))
    assert_equal(c.bucket_count(), 0)
    assert_equal(c.entry_count_for(_fp("u1"), T0), 0)


def test_an_expired_entry_found_on_lookup_is_dropped() raises:
    var c = AuthzDecisionCache()
    c.record_allow(_fp("u1"), _q(1), T0, NEVER)
    c.record_allow(_fp("u1"), _q(2), T0 + 200, NEVER)
    assert_false(c.allowed_at(_fp("u1"), _q(1), T0 + 300))
    # The other entry is untouched, and the dropped one does not come back.
    assert_true(c.allowed_at(_fp("u1"), _q(2), T0 + 300))
    assert_equal(c.entry_count_for(_fp("u1"), T0 + 300), 1)
    assert_false(c.allowed_at(_fp("u1"), _q(1), T0 + 300))


def test_expired_entries_are_dropped_when_a_bucket_is_written() raises:
    var c = AuthzDecisionCache()
    for i in range(AUTHZ_DECISION_CACHE_MAX_ENTRIES_PER_CREDENTIAL - 1):
        c.record_allow(_fp("u1"), _q(100 + i), T0, NEVER)
    c.record_allow(_fp("u1"), _q(1), T0 + 200, NEVER)
    # At T0 + 301 every entry but the last has expired; writing one more
    # keeps the live entry and the new one, and nothing else.
    c.record_allow(_fp("u1"), _q(2), T0 + 301, NEVER)
    assert_true(c.allowed_at(_fp("u1"), _q(1), T0 + 301))
    assert_true(c.allowed_at(_fp("u1"), _q(2), T0 + 301))
    assert_equal(c.entry_count_for(_fp("u1"), T0 + 301), 2)
    assert_false(c.allowed_at(_fp("u1"), _q(100), T0 + 301))


def test_a_full_bucket_evicts_the_entry_with_the_least_time_left() raises:
    # The entry whose credential expires first goes, wherever it sits.
    var c = AuthzDecisionCache()
    for i in range(AUTHZ_DECISION_CACHE_MAX_ENTRIES_PER_CREDENTIAL):
        var exp = NEVER
        if i == 5:
            exp = T0 + 50
        c.record_allow(_fp("u1"), _q(300 + i), T0, exp)
    c.record_allow(_fp("u1"), _q(1), T0 + 1, NEVER)
    assert_false(c.allowed_at(_fp("u1"), _q(305), T0 + 1))
    assert_true(c.allowed_at(_fp("u1"), _q(300), T0 + 1))
    assert_true(c.allowed_at(_fp("u1"), _q(1), T0 + 1))
    assert_equal(
        c.entry_count_for(_fp("u1"), T0 + 1),
        AUTHZ_DECISION_CACHE_MAX_ENTRIES_PER_CREDENTIAL,
    )


def test_one_credential_cannot_evict_another_credentials_allows() raises:
    var c = AuthzDecisionCache()
    c.record_allow(_fp("victim"), _q(1), T0, NEVER)
    for i in range(AUTHZ_DECISION_CACHE_MAX_ENTRIES_PER_CREDENTIAL * 4):
        c.record_allow(_fp("flood"), _q(1000 + i), T0, NEVER)
    assert_true(c.allowed_at(_fp("victim"), _q(1), T0))
    assert_equal(c.entry_count_for(_fp("victim"), T0), 1)
    assert_equal(
        c.entry_count_for(_fp("flood"), T0),
        AUTHZ_DECISION_CACHE_MAX_ENTRIES_PER_CREDENTIAL,
    )


def test_an_evicted_entry_answers_no_never_yes() raises:
    assert_equal(AUTHZ_DECISION_CACHE_MAX_ENTRIES_PER_CREDENTIAL, 64)
    var c = AuthzDecisionCache()
    var n = AUTHZ_DECISION_CACHE_MAX_ENTRIES_PER_CREDENTIAL + 8
    for i in range(n):
        # Later entries expire later, so the earliest are evicted first.
        c.record_allow(_fp("u1"), _q(2000 + i), T0 + Int64(i), NEVER)
    var now = T0 + Int64(n)
    var live = 0
    for i in range(n):
        if c.allowed_at(_fp("u1"), _q(2000 + i), now):
            live += 1
    assert_equal(live, AUTHZ_DECISION_CACHE_MAX_ENTRIES_PER_CREDENTIAL)
    for i in range(8):
        assert_false(c.allowed_at(_fp("u1"), _q(2000 + i), now))


def test_the_credential_count_is_bounded_and_the_least_recent_goes() raises:
    assert_equal(AUTHZ_DECISION_CACHE_MAX_CREDENTIALS, 512)
    var c = AuthzDecisionCache()
    for i in range(AUTHZ_DECISION_CACHE_MAX_CREDENTIALS):
        c.record_allow(_fp(String("cred-") + String(i)), _q(), T0, NEVER)
    # Every bucket is live. Reading cred-0 makes cred-1 the least recently
    # used.
    assert_true(c.allowed_at(_fp("cred-0"), _q(), T0 + 10))
    c.record_allow(_fp("newest"), _q(), T0 + 11, NEVER)
    assert_equal(c.bucket_count(), AUTHZ_DECISION_CACHE_MAX_CREDENTIALS)
    assert_true(c.allowed_at(_fp("newest"), _q(), T0 + 12))
    assert_true(c.allowed_at(_fp("cred-0"), _q(), T0 + 12))
    assert_equal(c.entry_count_for(_fp("cred-1"), T0 + 12), 0)
    assert_false(c.allowed_at(_fp("cred-1"), _q(), T0 + 12))
    assert_true(c.allowed_at(_fp("cred-2"), _q(), T0 + 12))


def test_dead_buckets_are_reclaimed_before_a_live_one_is_evicted() raises:
    var c = AuthzDecisionCache()
    for i in range(AUTHZ_DECISION_CACHE_MAX_CREDENTIALS - 1):
        c.record_allow(_fp(String("old-") + String(i)), _q(), T0, NEVER)
    # One credential recorded later stays live after the old ones expire.
    c.record_allow(_fp("live"), _q(), T0 + 200, NEVER)
    var late = T0 + 301
    c.record_allow(_fp("new"), _q(), late, NEVER)
    assert_true(c.allowed_at(_fp("new"), _q(), late))
    assert_true(c.allowed_at(_fp("live"), _q(), late))
    # Every expired bucket went, not only one.
    assert_equal(c.bucket_count(), 2)
    assert_false(c.allowed_at(_fp("old-0"), _q(), late))


def test_the_fingerprint_is_stable_separating_and_64_hex_characters() raises:
    var a = credential_fingerprint("token-a")
    assert_equal(a, credential_fingerprint("token-a"))
    assert_true(a != credential_fingerprint("token-b"))
    # SHA-256 of the empty string, lower-case hex.
    assert_equal(
        credential_fingerprint(""),
        "e3b0c44298fc1c149afbf4c8996fb92427ae41e4649b934ca495991b7852b855",
    )
    assert_equal(credential_fingerprint("token-a").byte_length(), 64)
    assert_true(credential_fingerprint("token-a") != "token-a")


def main() raises:
    TestSuite.discover_tests[__functions_in_module()]().run()
