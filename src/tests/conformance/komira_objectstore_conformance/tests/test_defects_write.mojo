# =============================================================================
# tests/test_defects_write.mojo
#   Each write case finds the defect it is there for: a store broken in one
#   way at a time (`DefectStore` over the in-memory store) fails that case,
#   with the violation that names the call, the key and what was wanted.
# =============================================================================
#
# `check_case` runs one case under the prefix `d/` and raises its first
# violation; `run_suite` runs all ten and reports each. Every defect here is
# deterministic: the race defects are built so that every interleaving of
# the writers breaks the rule (defect_store.mojo says how).
# =============================================================================

from std.testing import assert_equal, assert_true

from objectstore.shared_in_memory_conditional_store import SharedInMemoryConditionalStore

from komira_objectstore_conformance import (
    CASE_CLAIMS,
    CASE_CREATE_ONLY,
    CASE_CREATE_RACE,
    CASE_IDENTICAL_PUT,
    CASE_STREAMED,
    DEFECT_ACCEPTS_IDENTICAL,
    DEFECT_KEEPS_FAILED_BODY,
    DEFECT_LONG_HEAD,
    DEFECT_LOSERS_CONFLICT,
    DEFECT_NONE,
    DEFECT_OVERWRITES,
    DEFECT_PUT_FAILS,
    DEFECT_RACY_CHECK,
    DEFECT_STORES_LOSER,
    DEFECT_STREAM_OVERWRITES,
    DEFECT_SWALLOWS_BODY_ERROR,
    DEFECT_VANISHING_CONFLICT,
    DEFECT_WRONG_ETAG,
    DefectStore,
    IdenticalPut,
    check_case,
    run_suite,
)


comptime Broken = DefectStore[SharedInMemoryConditionalStore]


def broken(defect: UInt8) raises -> Broken:
    return Broken(SharedInMemoryConditionalStore(), defect)


def found(case_id: UInt8, defect: UInt8, identical: IdenticalPut) raises -> String:
    """The first violation `case` finds on a fresh store with `defect`, or
    `no violation`."""
    var store = broken(defect)
    try:
        check_case(case_id, store, String("d/"), identical)
    except v:
        return String(v)
    return String("no violation")


def starts(text: String, head: String) -> Bool:
    return text.find(head).or_else(-1) == 0


# ---- the rule the suite exists for ------------------------------------------


def test_a_store_that_accepts_a_second_create_only_write_fails_the_suite() raises:
    """A store whose create-only `conditional_put` writes over a used key
    fails create-only, identical-put and create-race, each with the call and
    key that broke the rule, and passes the cases that never write a used
    key."""
    var report = run_suite(broken(DEFECT_OVERWRITES), String("d/"), IdenticalPut.refused())
    assert_true(not report.passed())
    assert_equal(
        String(report),
        String(
            "PASS claims\n"
            + "FAIL create-only: conditional_put of d/create-only/object: wanted a refusal"
            + " (ALREADY_EXISTS or PRECONDITION), got success\n"
            + "FAIL identical-put: conditional_put of d/identical-put/object: wanted a refusal"
            + " (ALREADY_EXISTS or PRECONDITION), got success\n"
            + "FAIL create-race: conditional_put of d/create-race/different: wanted 1 of 8"
            + " writers created, got 8 created, 0 answered CONFLICT\n"
            + "PASS streamed\n"
            + "PASS range\n"
            + "PASS head\n"
            + "PASS delete\n"
            + "PASS list\n"
            + "PASS pages\n"
        ),
    )


def test_the_unbroken_wrapper_passes_every_case() raises:
    """With no defect the wrapper is the store it wraps: the suite passes, so
    each failure below is the defect's alone."""
    var report = run_suite(broken(DEFECT_NONE), String("d/"), IdenticalPut.refused())
    assert_true(report.passed(), String(report))


# ---- claims -----------------------------------------------------------------


def test_claims_finds_a_write_answer_unlike_the_object() raises:
    """A write that answers an etag `head` does not give fails claims."""
    var v = found(CASE_CLAIMS, DEFECT_WRONG_ETAG, IdenticalPut.refused())
    assert_true(starts(v, "claims: conditional_put of d/object: wanted etag "), v)


def test_claims_finds_a_head_longer_than_the_object() raises:
    """A HEAD one byte longer than what was written fails claims."""
    assert_equal(
        found(CASE_CLAIMS, DEFECT_LONG_HEAD, IdenticalPut.refused()),
        String("claims: head of d/object: wanted size 32, got size 33"),
    )


# ---- create-only ------------------------------------------------------------


def test_create_only_finds_a_streamed_overwrite() raises:
    """A store whose whole create refuses a used key but whose streamed
    create writes over it fails create-only on put_stream."""
    assert_equal(
        found(CASE_CREATE_ONLY, DEFECT_STREAM_OVERWRITES, IdenticalPut.refused()),
        String(
            "create-only: put_stream of d/object: wanted a refusal (ALREADY_EXISTS),"
            + " got success"
        ),
    )


def test_create_only_finds_a_refusal_that_still_wrote() raises:
    """A create that is refused but writes its bytes all the same leaves the
    key holding other bytes than the first write's."""
    assert_equal(
        found(CASE_CREATE_ONLY, DEFECT_STORES_LOSER, IdenticalPut.refused()),
        String(
            "create-only: get_stream of d/object: wanted 64 bytes, got 64 bytes, the"
            + " first wrong one at offset 0"
        ),
    )


def test_create_only_reports_a_write_that_fails() raises:
    """A create that fails is reported with the store's own error."""
    assert_equal(
        found(CASE_CREATE_ONLY, DEFECT_PUT_FAILS, IdenticalPut.refused()),
        String(
            "create-only: conditional_put of d/object: wanted success, got"
            + " StoreError[TRANSPORT] conditional_put failed on purpose (DefectStore)"
        ),
    )


# ---- identical-put ----------------------------------------------------------


def test_identical_put_holds_a_store_to_what_was_declared() raises:
    """A store that accepts an identical create fails when it is declared to
    refuse one, and passes when it is declared to accept one."""
    assert_equal(
        found(CASE_IDENTICAL_PUT, DEFECT_ACCEPTS_IDENTICAL, IdenticalPut.refused()),
        String(
            "identical-put: conditional_put of d/object: wanted a refusal"
            + " (ALREADY_EXISTS or PRECONDITION), got success"
        ),
    )
    assert_equal(
        found(CASE_IDENTICAL_PUT, DEFECT_ACCEPTS_IDENTICAL, IdenticalPut.accepted()),
        String("no violation"),
    )


def test_identical_put_finds_a_refusal_where_acceptance_was_declared() raises:
    """A store that refuses an identical create fails when it is declared to
    accept one."""
    var v = found(CASE_IDENTICAL_PUT, DEFECT_NONE, IdenticalPut.accepted())
    assert_true(
        starts(v, "identical-put: conditional_put of d/object: wanted success, got "), v
    )


# ---- create-race ------------------------------------------------------------


def test_create_race_finds_a_check_then_write() raises:
    """A create that checks for the key and writes in a second step, with
    every writer checking before any writes, lets all eight writers in."""
    assert_equal(
        found(CASE_CREATE_RACE, DEFECT_RACY_CHECK, IdenticalPut.refused()),
        String(
            "create-race: conditional_put of d/different: wanted 1 of 8 writers created,"
            + " got 8 created, 0 answered CONFLICT"
        ),
    )


def test_create_race_takes_conflict_for_a_loser() raises:
    """Losers answered CONFLICT (as S3 may answer racing writers) pass, so
    long as one writer created the key and it holds that writer's bytes."""
    assert_equal(
        found(CASE_CREATE_RACE, DEFECT_LOSERS_CONFLICT, IdenticalPut.refused()),
        String("no violation"),
    )


def test_create_race_finds_writers_that_all_vanished() raises:
    """Every writer answered CONFLICT and none stored: the key holds
    nothing, which no writer's answer allows."""
    var v = found(CASE_CREATE_RACE, DEFECT_VANISHING_CONFLICT, IdenticalPut.refused())
    assert_true(starts(v, "create-race: get_stream of d/different: wanted success, got "), v)


def test_create_race_finds_a_loser_that_overwrote_the_winner() raises:
    """A refused writer that writes its bytes all the same leaves the key
    holding a loser's bytes, not the winner's."""
    var v = found(CASE_CREATE_RACE, DEFECT_STORES_LOSER, IdenticalPut.refused())
    assert_true(
        starts(v, "create-race: get_stream of d/different: wanted 256 bytes of a writer"), v
    )


def test_create_race_reports_writers_that_fail() raises:
    """A writer that fails with another error than a refusal is reported
    with that error."""
    assert_equal(
        found(CASE_CREATE_RACE, DEFECT_PUT_FAILS, IdenticalPut.refused()),
        String(
            "create-race: conditional_put of d/different: wanted success or a refusal"
            + " (ALREADY_EXISTS or PRECONDITION), got StoreError[TRANSPORT] conditional_put"
            + " failed on purpose (DefectStore)"
        ),
    )


# ---- streamed ---------------------------------------------------------------


def test_streamed_finds_a_failed_body_kept() raises:
    """A store that keeps what a failed body gave before it failed leaves an
    object under the key."""
    assert_equal(
        found(CASE_STREAMED, DEFECT_KEEPS_FAILED_BODY, IdenticalPut.refused()),
        String("streamed: head of d/fails-at-once: wanted a refusal (NOT_FOUND), got success"),
    )


def test_streamed_finds_the_body_error_replaced() raises:
    """A store that answers a failed body with an error of its own, not the
    body's, fails streamed."""
    assert_equal(
        found(CASE_STREAMED, DEFECT_SWALLOWS_BODY_ERROR, IdenticalPut.refused()),
        String(
            "streamed: put_stream of d/fails-at-once: wanted the body's own error"
            + " (the conformance suite's body failed after 0 bytes), got"
            + " StoreError[TRANSPORT] put_stream: the body failed (DefectStore)"
        ),
    )


def main() raises:
    test_a_store_that_accepts_a_second_create_only_write_fails_the_suite()
    test_the_unbroken_wrapper_passes_every_case()
    test_claims_finds_a_write_answer_unlike_the_object()
    test_claims_finds_a_head_longer_than_the_object()
    test_create_only_finds_a_streamed_overwrite()
    test_create_only_finds_a_refusal_that_still_wrote()
    test_create_only_reports_a_write_that_fails()
    test_identical_put_holds_a_store_to_what_was_declared()
    test_identical_put_finds_a_refusal_where_acceptance_was_declared()
    test_create_race_finds_a_check_then_write()
    test_create_race_takes_conflict_for_a_loser()
    test_create_race_finds_writers_that_all_vanished()
    test_create_race_finds_a_loser_that_overwrote_the_winner()
    test_create_race_reports_writers_that_fail()
    test_streamed_finds_a_failed_body_kept()
    test_streamed_finds_the_body_error_replaced()
    print("[test_defects_write] PASS")
