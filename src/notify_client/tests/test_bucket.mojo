# =============================================================================
# notify_client/tests/test_bucket.mojo -- the time bucket and the dedupe-key
#   builders.
# =============================================================================
#
# What each test proves:
#   * test_the_bucket_is_a_floor_over_300_seconds: the window is 300 s in
#     microseconds; the bucket is `floor(now_us / W)` on both sides of each
#     grid line; on the negative side it is a floor, not a truncation (-1 is
#     bucket -1, not 0, so -1 and +1 never share a bucket); the extremes of
#     Int64 answer without overflow; and the bucketed key is exactly
#     `<kind>:<parts>:<bucket>`, with two kinds' keys for one subject apart.
#     Catches a truncating division, a negation that overflows at Int64.MIN,
#     a key without the bucket, and a key without its kind.
#   * test_a_key_is_its_kind_and_its_parts: `dedupe_key`'s shape for one and
#     for several parts, and the accepting side of each limit (a 63-byte kind,
#     a 200-byte key, a space and a `~` in a part).
#   * test_what_a_key_refuses: each refusal with its exact message, before any
#     key is returned: an empty, long, capital-led, digit-led or `-`-holding
#     kind; no part, an empty part, a part holding `:` (which would make
#     `a` + `b:c` and `a:b` + `c` one key), a tab or a byte above 0x7E; a
#     201-byte key; and the bucketed builder refusing as the plain one does.
# =============================================================================

from std.testing import assert_equal, assert_false, assert_true

from notify_client import (
    DEDUPE_KEY_MAX_BYTES,
    KIND_MAX_BYTES,
    SERVICE_EVENT_WINDOW_US,
    bucketed_dedupe_key,
    check_kind,
    dedupe_key,
    service_event_bucket,
)


def _one(part: String) -> List[String]:
    var out = List[String]()
    out.append(part)
    return out^


def _refusal(kind: String, parts: List[String]) -> String:
    try:
        return String("<accepted: ") + dedupe_key(kind, parts) + ">"
    except e:
        return String(e)


def test_the_bucket_is_a_floor_over_300_seconds() raises:
    assert_equal(SERVICE_EVENT_WINDOW_US, Int64(300_000_000), "the window is 300 s in microseconds")
    assert_equal(service_event_bucket(Int64(0)), Int64(0))
    assert_equal(service_event_bucket(SERVICE_EVENT_WINDOW_US - Int64(1)), Int64(0))
    assert_equal(service_event_bucket(SERVICE_EVENT_WINDOW_US), Int64(1))
    assert_equal(service_event_bucket(SERVICE_EVENT_WINDOW_US * Int64(7) + Int64(5)), Int64(7))
    # The negative side: a floor. A truncation would answer 0 for -1.
    assert_equal(service_event_bucket(Int64(-1)), Int64(-1))
    assert_false(
        service_event_bucket(Int64(-1)) == service_event_bucket(Int64(1)),
        "-1 and +1 are in different buckets",
    )
    assert_equal(service_event_bucket(-SERVICE_EVENT_WINDOW_US + Int64(1)), Int64(-1))
    assert_equal(service_event_bucket(-SERVICE_EVENT_WINDOW_US), Int64(-1))
    assert_equal(service_event_bucket(-SERVICE_EVENT_WINDOW_US - Int64(1)), Int64(-2))
    # The extremes of Int64.
    assert_equal(service_event_bucket(Int64.MAX), Int64(30_744_573_456))
    assert_equal(service_event_bucket(Int64.MIN), Int64(-30_744_573_457))
    # The key: `<kind>:<parts>:<bucket>`, exactly.
    var job = String("0190a5b2-7c3d-7e4f-8a9b-0c1d2e3f4a5b")
    var at = SERVICE_EVENT_WINDOW_US * Int64(4)
    assert_equal(
        bucketed_dedupe_key(String("service_crashloop"), _one(job), at),
        String("service_crashloop:") + job + ":4",
    )
    assert_equal(
        bucketed_dedupe_key(String("service_restart_held"), _one(job), at),
        String("service_restart_held:") + job + ":4",
        "another kind for the same job is another key",
    )
    assert_equal(
        bucketed_dedupe_key(String("service_crashloop"), _one(job), Int64(-1)),
        String("service_crashloop:") + job + ":-1",
    )
    print("  test_the_bucket_is_a_floor_over_300_seconds PASS")


def test_a_key_is_its_kind_and_its_parts() raises:
    assert_equal(dedupe_key(String("job_failed"), _one(String("j-1"))), "job_failed:j-1")
    var parts: List[String] = [String("r-7"), String("c-3"), String("person-2")]
    assert_equal(dedupe_key(String("review_comment"), parts), "review_comment:r-7:c-3:person-2")
    assert_equal(KIND_MAX_BYTES, 63)
    var long_kind = String("k") + String("_") * 62
    check_kind(long_kind)
    assert_equal(dedupe_key(long_kind, _one(String("x"))), long_kind + ":x")
    assert_equal(DEDUPE_KEY_MAX_BYTES, 200)
    # "a:" is 2 bytes, so a 198-byte part makes a key of exactly 200.
    var full = dedupe_key(String("a"), _one(String("p") * 198))
    assert_equal(full.byte_length(), 200)
    assert_equal(dedupe_key(String("a9_z"), _one(String("one two~"))), "a9_z:one two~")
    print("  test_a_key_is_its_kind_and_its_parts PASS")


def test_what_a_key_refuses() raises:
    var x = _one(String("x"))
    assert_equal(_refusal(String(""), x), "notify_client: the kind is empty")
    assert_equal(_refusal(String("k") * 64, x), "notify_client: the kind is over 63 bytes")
    assert_equal(
        _refusal(String("Job_failed"), x), "notify_client: the kind does not start with a letter a to z"
    )
    assert_equal(
        _refusal(String("9lives"), x), "notify_client: the kind does not start with a letter a to z"
    )
    assert_equal(
        _refusal(String("job-failed"), x), "notify_client: the kind holds a byte outside [a-z0-9_]"
    )
    assert_equal(
        _refusal(String("jobFailed"), x), "notify_client: the kind holds a byte outside [a-z0-9_]"
    )
    assert_equal(
        _refusal(String("job_failed"), List[String]()),
        "notify_client: a dedupe key needs at least one part",
    )
    var empty_second: List[String] = [String("a"), String("")]
    assert_equal(_refusal(String("job_failed"), empty_second), "notify_client: key part 1 is empty")
    var colon: List[String] = [String("a"), String("b:c")]
    assert_equal(_refusal(String("job_failed"), colon), "notify_client: key part 1 holds a ':'")
    assert_equal(
        _refusal(String("job_failed"), _one(String("a\tb"))),
        "notify_client: key part 0 holds a byte outside printable ASCII",
    )
    assert_equal(
        _refusal(String("job_failed"), _one(String("café"))),
        "notify_client: key part 0 holds a byte outside printable ASCII",
    )
    assert_equal(
        _refusal(String("job_failed"), _one(chr(0x7F))),
        "notify_client: key part 0 holds a byte outside printable ASCII",
    )
    assert_equal(
        _refusal(String("a"), _one(String("p") * 199)),
        "notify_client: the dedupe key is over 200 bytes",
    )
    var msg = String("<accepted>")
    try:
        _ = bucketed_dedupe_key(String("Bad"), x, Int64(0))
    except e:
        msg = String(e)
    assert_equal(msg, "notify_client: the kind does not start with a letter a to z")
    msg = String("<accepted>")
    try:
        _ = bucketed_dedupe_key(String("job_failed"), _one(String("a:b")), Int64(0))
    except e:
        msg = String(e)
    assert_equal(msg, "notify_client: key part 0 holds a ':'")
    print("  test_what_a_key_refuses PASS")


def main() raises:
    test_the_bucket_is_a_floor_over_300_seconds()
    test_a_key_is_its_kind_and_its_parts()
    test_what_a_key_refuses()
    print("PASS notify_client bucket")
