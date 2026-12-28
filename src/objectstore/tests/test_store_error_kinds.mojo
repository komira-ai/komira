# =============================================================================
# tests/test_store_error_kinds.mojo
#   StoreError's kinds, as values and as the text of a raised Error.
# =============================================================================

from std.testing import assert_equal, assert_false, assert_true

from objectstore.cas_manifest import is_not_found, is_precondition
from objectstore.types import (
    STORE_ERR_ALREADY_EXISTS,
    STORE_ERR_BAD_DIGEST,
    STORE_ERR_CONFLICT,
    STORE_ERR_INVALID_KEY,
    STORE_ERR_INVALID_PART,
    STORE_ERR_MALFORMED,
    STORE_ERR_NOT_FOUND,
    STORE_ERR_NOT_SENT,
    STORE_ERR_PERMISSION_DENIED,
    STORE_ERR_PRECONDITION,
    STORE_ERR_STALLED,
    STORE_ERR_THROTTLED,
    STORE_ERR_TOO_LARGE,
    STORE_ERR_TRANSPORT,
    StoreError,
    _STORE_ERR_LAST,
)


def test_every_kind_reads_back_from_its_text() raises:
    """Each kind up to the last survives `to_error` -> `kind_of`, and no two
    kinds share a name; the number past the last is no kind."""
    var names = List[String]()
    for k in range(1, Int(_STORE_ERR_LAST) + 1):
        var e = StoreError(UInt8(k), String("m"), 0).to_error()
        assert_equal(Int(StoreError.kind_of(String(e))), k)
        var name = StoreError.kind_name(UInt8(k))
        assert_true(name != "UNKNOWN")
        for j in range(len(names)):
            assert_true(names[j] != name, "two kinds named " + name)
        names.append(name)
    assert_equal(StoreError.kind_name(UInt8(0)), String("UNKNOWN"))
    assert_equal(StoreError.kind_name(_STORE_ERR_LAST + 1), String("UNKNOWN"))
    var past = StoreError(_STORE_ERR_LAST + 1, String("m"), 0).to_error()
    assert_equal(Int(StoreError.kind_of(String(past))), 0)


def test_not_sent_and_stalled() raises:
    """The kinds of a request that got no answer: numbers 14 and 15, their
    names, factories (no HTTP status) and predicates."""
    assert_equal(Int(STORE_ERR_NOT_SENT), 14)
    assert_equal(Int(STORE_ERR_STALLED), 15)
    var n = StoreError.not_sent(String("x"))
    assert_true(n.is_not_sent())
    assert_false(n.is_stalled())
    assert_false(n.is_transport())
    assert_equal(n.http_status, 0)
    var s = StoreError.stalled(String("x"))
    assert_true(s.is_stalled())
    assert_false(s.is_not_sent())
    assert_equal(s.http_status, 0)
    assert_equal(String(n.to_error()), String("StoreError[NOT_SENT] x"))
    assert_equal(String(s.to_error()), String("StoreError[STALLED] x"))
    assert_equal(Int(StoreError.kind_of(String("StoreError[NOT_SENT] x"))), 14)
    assert_equal(Int(StoreError.kind_of(String("StoreError[STALLED] x"))), 15)


def test_the_new_kinds() raises:
    """The factories of the six new kinds set their kind, their predicate
    and the HTTP status S3 answers them with."""
    var a = StoreError.already_exists(String("x"))
    assert_true(a.is_already_exists())
    assert_equal(a.http_status, 412)
    var c = StoreError.conflict(String("x"))
    assert_true(c.is_conflict())
    assert_equal(c.http_status, 409)
    var d = StoreError.bad_digest(String("x"))
    assert_true(d.is_bad_digest())
    assert_equal(d.http_status, 400)
    var t = StoreError.too_large(String("x"))
    assert_true(t.is_too_large())
    assert_equal(t.http_status, 400)
    var p = StoreError.invalid_part(String("x"))
    assert_true(p.is_invalid_part())
    assert_equal(p.http_status, 400)
    var k = StoreError.invalid_key(String("x"))
    assert_true(k.is_invalid_key())
    assert_equal(k.http_status, 400)
    assert_false(a.is_conflict())
    assert_false(c.is_already_exists())
    assert_equal(Int(a.kind), Int(STORE_ERR_ALREADY_EXISTS))
    assert_equal(Int(c.kind), Int(STORE_ERR_CONFLICT))
    assert_equal(Int(d.kind), Int(STORE_ERR_BAD_DIGEST))
    assert_equal(Int(t.kind), Int(STORE_ERR_TOO_LARGE))
    assert_equal(Int(p.kind), Int(STORE_ERR_INVALID_PART))
    assert_equal(Int(k.kind), Int(STORE_ERR_INVALID_KEY))


def test_only_transient_kinds_retry() raises:
    """THROTTLED, TRANSPORT and CONFLICT retry, and so do NOT_SENT and
    STALLED, which were TRANSPORT before they had kinds of their own; every
    other kind does not."""
    for k in range(1, Int(_STORE_ERR_LAST) + 1):
        var e = StoreError(UInt8(k), String("m"), 0)
        var want = (
            UInt8(k) == STORE_ERR_THROTTLED
            or UInt8(k) == STORE_ERR_TRANSPORT
            or UInt8(k) == STORE_ERR_CONFLICT
            or UInt8(k) == STORE_ERR_NOT_SENT
            or UInt8(k) == STORE_ERR_STALLED
        )
        assert_equal(e.is_retryable(), want, "kind " + StoreError.kind_name(UInt8(k)))


def test_error_text_is_exact() raises:
    """The text is one line: the token, the message with CR and LF as
    spaces, then ` status=<http>` when there is a status."""
    assert_equal(
        String(StoreError.already_exists(String("put of a/b")).to_error()),
        String("StoreError[ALREADY_EXISTS] put of a/b status=412"),
    )
    assert_equal(
        String(StoreError.transport(String("line one\nline\rtwo")).to_error()),
        String("StoreError[TRANSPORT] line one line two"),
    )


def test_kind_of_reads_the_first_token_only() raises:
    """No token, an unknown name or an unclosed token is 0; with two tokens
    (a key that quotes one) the first is the kind."""
    assert_equal(Int(StoreError.kind_of(String("plain failure"))), 0)
    assert_equal(Int(StoreError.kind_of(String("StoreError[NO_SUCH_KIND] x"))), 0)
    assert_equal(Int(StoreError.kind_of(String("StoreError[CONFLICT"))), 0)
    assert_equal(
        Int(StoreError.kind_of(String("StoreError[CONFLICT] key StoreError[NOT_FOUND]"))),
        Int(STORE_ERR_CONFLICT),
    )


def test_cas_readers_agree() raises:
    """The CAS substrate's readers take ALREADY_EXISTS (status=412) and
    PRECONDITION for a lost conditional write and NOT_FOUND for absence;
    CONFLICT and the refusals read as neither."""
    assert_true(is_precondition(String(StoreError.already_exists(String("k")).to_error())))
    assert_true(is_precondition(String(StoreError.precondition(String("k")).to_error())))
    assert_true(is_not_found(String(StoreError.not_found(String("k")).to_error())))
    var others = List[StoreError]()
    others.append(StoreError.conflict(String("k")))
    others.append(StoreError.bad_digest(String("k")))
    others.append(StoreError.too_large(String("k")))
    others.append(StoreError.invalid_part(String("k")))
    others.append(StoreError.invalid_key(String("k")))
    others.append(StoreError.permission_denied(String("k")))
    others.append(StoreError.malformed(String("k")))
    for i in range(len(others)):
        var text = String(others[i].to_error())
        assert_false(is_precondition(text), text)
        assert_false(is_not_found(text), text)
    assert_equal(Int(STORE_ERR_NOT_FOUND), 1)
    assert_equal(Int(STORE_ERR_PERMISSION_DENIED), 2)
    assert_equal(Int(STORE_ERR_PRECONDITION), 4)
    assert_equal(Int(STORE_ERR_MALFORMED), 6)


def main() raises:
    test_every_kind_reads_back_from_its_text()
    test_the_new_kinds()
    test_not_sent_and_stalled()
    test_only_transient_kinds_retry()
    test_error_text_is_exact()
    test_kind_of_reads_the_first_token_only()
    test_cas_readers_agree()
    print("[test_store_error_kinds] PASS")
