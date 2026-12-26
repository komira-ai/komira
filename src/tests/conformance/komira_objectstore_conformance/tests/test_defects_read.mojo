# =============================================================================
# tests/test_defects_read.mojo
#   Each read, delete and listing case finds the defect it is there for, and
#   a run reports the violations its clean-up finds.
# =============================================================================
#
# As in test_defects_write.mojo: `DefectStore` over the in-memory store,
# broken in one way at a time, and `check_case` under the prefix `d/`.
# =============================================================================

from std.testing import assert_equal, assert_true

from objectstore.path import Path
from objectstore.refined_store import CompletedPart
from objectstore.shared_in_memory_conditional_store import SharedInMemoryConditionalStore
from objectstore.types import WritePrecondition

from komira_objectstore_conformance import (
    CASE_DELETE,
    CASE_HEAD,
    CASE_LIST,
    CASE_PAGES,
    CASE_RANGE,
    DEFECT_ABSENT_FORBIDDEN,
    DEFECT_ACCEPTS_ZERO_MAX_KEYS,
    DEFECT_CUTS_LAST_BYTE,
    DEFECT_DELETE_ABSENT_FAILS,
    DEFECT_DROPS_NON_ASCII,
    DEFECT_FLIPS_BYTE,
    DEFECT_HEAD_FINDS_ABSENT,
    DEFECT_HEAD_FAILS,
    DEFECT_IGNORES_MAX_KEYS,
    DEFECT_LARGE_CHUNKS,
    DEFECT_LISTS_DELETED,
    DEFECT_LONG_HEAD,
    DEFECT_NEVER_ENDS,
    DEFECT_NONE,
    DEFECT_PAST_END_EMPTY,
    DEFECT_RANGE_WRONG,
    DEFECT_UNORDERED,
    DefectStore,
    IdenticalPut,
    PieceSource,
    case_name,
    check_case,
    run_suite,
)


comptime Broken = DefectStore[SharedInMemoryConditionalStore]

comptime LIVE_KEYS = (
    "d/a (1 bytes), d/a/b (3 bytes), d/b (0 bytes), d/d (9 bytes), d/e (6 bytes),"
    + " d/k1 (11 bytes), d/k10 (10 bytes), d/k2 (2 bytes), d/x y/caf\u00e9 (7 bytes)"
)


def broken(defect: UInt8) raises -> Broken:
    return Broken(SharedInMemoryConditionalStore(), defect)


def found(case_id: UInt8, defect: UInt8) raises -> String:
    """The first violation `case` finds on a fresh store with `defect`, or
    `no violation`."""
    var store = broken(defect)
    try:
        check_case(case_id, store, String("d/"), IdenticalPut.refused())
    except v:
        return String(v)
    return String("no violation")


def starts(text: String, head: String) -> Bool:
    return text.find(head).or_else(-1) == 0


# ---- range ------------------------------------------------------------------


def test_range_finds_a_read_cut_short() raises:
    """A read that loses the object's last byte fails range."""
    assert_equal(
        found(CASE_RANGE, DEFECT_CUTS_LAST_BYTE),
        String("range: get_stream of d/object bytes=0-999: wanted 1000 bytes, got 999 bytes"),
    )


def test_range_finds_a_wrong_byte() raises:
    """A read with one byte changed fails range, naming where."""
    assert_equal(
        found(CASE_RANGE, DEFECT_FLIPS_BYTE),
        String(
            "range: get_stream of d/object bytes=0-999: wanted 1000 bytes, got 1000"
            + " bytes, the first wrong one at offset 3"
        ),
    )


def test_range_finds_a_read_past_the_end_answered_empty() raises:
    """A read that starts past the end of the object must be refused, not
    answered with no bytes."""
    assert_equal(
        found(CASE_RANGE, DEFECT_PAST_END_EMPTY),
        String("range: get_stream of d/object bytes=1001-: wanted a refusal (MALFORMED), got success"),
    )


def test_range_finds_an_absent_key_answered_forbidden() raises:
    """A read of a key that holds nothing must be NOT_FOUND."""
    var v = found(CASE_RANGE, DEFECT_ABSENT_FORBIDDEN)
    assert_true(
        starts(
            v,
            "range: get_stream of d/absent: wanted a refusal (NOT_FOUND), got"
            + " StoreError[PERMISSION_DENIED]",
        ),
        v,
    )


def test_range_finds_a_wrong_byte_from_get_range() raises:
    """`get_range` must give the object's bytes too, not only the streamed
    read."""
    assert_equal(
        found(CASE_RANGE, DEFECT_RANGE_WRONG),
        String(
            "range: get_range of d/object bytes=0-999: wanted 1000 bytes, got 1000"
            + " bytes, the first wrong one at offset 3"
        ),
    )


def test_range_finds_a_chunk_larger_than_asked() raises:
    """A streamed read must give no chunk larger than `chunk_bytes`."""
    assert_equal(
        found(CASE_RANGE, DEFECT_LARGE_CHUNKS),
        String(
            "range: get_stream of d/object bytes=0-999: wanted chunks of at most 64"
            + " bytes, got a chunk of 1000 bytes"
        ),
    )


# ---- head -------------------------------------------------------------------


def test_head_finds_a_wrong_length() raises:
    """A HEAD one byte longer than the object fails head on the empty
    object first."""
    assert_equal(
        found(CASE_HEAD, DEFECT_LONG_HEAD),
        String("head: head of d/empty: wanted size 0, got size 1"),
    )


def test_head_reports_a_head_that_fails() raises:
    """A HEAD that fails is reported with the store's own error."""
    assert_equal(
        found(CASE_HEAD, DEFECT_HEAD_FAILS),
        String(
            "head: head of d/empty: wanted success, got StoreError[TRANSPORT] head failed"
            + " on purpose (DefectStore)"
        ),
    )


def test_head_finds_an_absent_key_answered() raises:
    """`head` of a key that holds nothing must be NOT_FOUND."""
    assert_equal(
        found(CASE_HEAD, DEFECT_HEAD_FINDS_ABSENT),
        String("head: head of d/absent: wanted a refusal (NOT_FOUND), got success"),
    )


# ---- delete -----------------------------------------------------------------


def test_delete_finds_a_delete_of_an_absent_key_refused() raises:
    """Deleting a key that holds nothing must succeed."""
    assert_equal(
        found(CASE_DELETE, DEFECT_DELETE_ABSENT_FAILS),
        String(
            "delete: delete of d/object: wanted success, got StoreError[NOT_FOUND] delete"
            + " of d/object: no object (DefectStore) status=404"
        ),
    )


def test_delete_finds_a_deleted_key_still_listed() raises:
    """A deleted key must be gone from the listing."""
    assert_equal(
        found(CASE_DELETE, DEFECT_LISTS_DELETED),
        String("delete: list_page of d/: wanted no keys, got d/object (100 bytes)"),
    )


# ---- list -------------------------------------------------------------------


def test_list_finds_a_key_left_out() raises:
    """A listing that leaves out a key that is not ASCII fails list."""
    var want = String(LIVE_KEYS)
    var got = want.replace(String(", d/x y/caf\u00e9 (7 bytes)"), String(""))
    assert_equal(
        found(CASE_LIST, DEFECT_DROPS_NON_ASCII),
        String("list: list_page of d/: wanted ") + want + ", got " + got,
    )


def test_list_finds_keys_out_of_order() raises:
    """A listing in another order than the keys' bytes fails list."""
    var v = found(CASE_LIST, DEFECT_UNORDERED)
    assert_true(
        starts(v, String("list: list_page of d/: wanted ") + String(LIVE_KEYS) + ", got d/x y/"),
        v,
    )


def test_list_finds_a_deleted_key_listed() raises:
    """A key deleted and not written again must not be listed."""
    var v = found(CASE_LIST, DEFECT_LISTS_DELETED)
    assert_true(starts(v, String("list: list_page of d/: wanted ") + String(LIVE_KEYS)), v)
    assert_true(v.find("d/c (4 bytes)").or_else(-1) > 0, v)


# ---- pages ------------------------------------------------------------------


def test_pages_finds_a_page_longer_than_asked() raises:
    """A page with more keys than `max_keys` fails pages."""
    assert_equal(
        found(CASE_PAGES, DEFECT_IGNORES_MAX_KEYS),
        String("pages: list_page of d/: wanted at most 1 keys on a page, got 5 keys"),
    )


def test_pages_stops_a_listing_that_never_ends() raises:
    """A listing whose every page says there is another is stopped and
    reported."""
    assert_equal(
        found(CASE_PAGES, DEFECT_NEVER_ENDS),
        String(
            "pages: list_page of d/: wanted a last page within 10 pages, got a next"
            + " cursor after 10 pages"
        ),
    )


def test_pages_finds_a_page_size_below_one_accepted() raises:
    """`max_keys` 0 must be refused as MALFORMED."""
    assert_equal(
        found(CASE_PAGES, DEFECT_ACCEPTS_ZERO_MAX_KEYS),
        String("pages: list_page of d/: wanted a refusal (MALFORMED), got success"),
    )


def test_pages_finds_a_key_deleted_between_pages_listed() raises:
    """A key deleted between two pages must not be on a later page."""
    var v = found(CASE_PAGES, DEFECT_LISTS_DELETED)
    assert_equal(
        v,
        String(
            "pages: list_page of d/: wanted d/p0 (1 bytes), d/p1 (2 bytes), d/p3 (4 bytes),"
            + " d/p4 (5 bytes), got d/p0 (1 bytes), d/p1 (2 bytes), d/p2 (3 bytes),"
            + " d/p3 (4 bytes), d/p4 (5 bytes)"
        ),
    )


# ---- a run, and the wrapper -------------------------------------------------


def test_a_run_reports_the_violation_its_clean_up_finds() raises:
    """When a case passes but its clean-up cannot empty the prefix (a deleted
    key stays listed), the case fails with the clean-up's violation."""
    var report = run_suite(broken(DEFECT_LISTS_DELETED), String("c/"), IdenticalPut.refused())
    var text = String(report)
    assert_true(
        starts(
            text,
            "FAIL claims: list_page of c/claims/: wanted no keys, got c/claims/empty"
            + " (0 bytes), c/claims/object (32 bytes), c/claims/streamed (40 bytes)\n",
        ),
        text,
    )
    assert_equal(len(report.failed_cases()), 10, text)


def test_case_names_are_the_prefixes_of_a_run() raises:
    """Each case's name, as a run's prefixes and lines use it."""
    assert_equal(case_name(CASE_RANGE), String("range"))
    assert_equal(case_name(CASE_PAGES), String("pages"))
    assert_equal(case_name(UInt8(0)), String("unknown case 0"))
    var store = broken(DEFECT_NONE)
    var raised = String("")
    try:
        check_case(UInt8(11), store, String("d/"), IdenticalPut.refused())
    except v:
        raised = String(v)
    assert_equal(raised, String("unknown case 11: check_case of d/: wanted a case 1..10, got 11"))


def test_the_wrapper_passes_the_verbs_no_case_uses() raises:
    """Multipart (an aborted upload then takes no part), copy, the
    conditional delete and the coalescing policy reach the wrapped store
    unchanged, so a later case that uses them sees the store itself."""
    var store = broken(DEFECT_NONE)
    var key = Path.parse("w/object")
    var meta = store.put(key, List[UInt8](length=3, fill=UInt8(7)))
    assert_equal(store.compare_and_swap(key, List[UInt8](length=4, fill=UInt8(8)), meta.etag).size, 4)
    var copied = store.copy_object(key, String(""), Path.parse("w/copy"))
    assert_equal(copied.size, 4)
    store.delete_if_match(Path.parse("w/copy"), copied.etag)
    var upload = store.create_upload(Path.parse("w/parts"))
    var body = PieceSource(List[UInt8](length=5, fill=UInt8(9)), 2)
    var etag = store.upload_part(Path.parse("w/parts"), upload, 1, 4, body)
    var parts = List[CompletedPart]()
    parts.append(CompletedPart(1, etag))
    var joined = store.complete_upload(
        Path.parse("w/parts"), upload, parts, WritePrecondition.if_none_match_star()
    )
    assert_equal(joined.size, 5)
    var gone = store.create_upload(Path.parse("w/gone"))
    store.abort_upload(Path.parse("w/gone"), gone)
    var after_abort = String("")
    try:
        var late = PieceSource(List[UInt8](length=2, fill=UInt8(9)), 2)
        _ = store.upload_part(Path.parse("w/gone"), gone, 1, 4, late)
    except e:
        after_abort = String(e)
    assert_equal(
        after_abort,
        String(
            "StoreError[NOT_FOUND] SharedInMemoryConditionalStore.upload_part: no open upload "
            + gone.text + " of w/gone status=404"
        ),
    )
    assert_equal(len(store.get(key)), 4)
    assert_equal(len(store.get_range(key, Int64(1), Int64(2))), 2)
    assert_equal(len(store.list_with_delimiter(Path.parse("w/")).objects), 2)
    var policy = store.coalesce_policy()
    var wrapped = SharedInMemoryConditionalStore().coalesce_policy()
    assert_equal(policy.max_gap_bytes, wrapped.max_gap_bytes)
    assert_equal(policy.max_request_bytes, wrapped.max_request_bytes)
    assert_equal(policy.max_concurrency, wrapped.max_concurrency)
    var other = store.clone()
    assert_equal(other.head(key).size, 4)


def main() raises:
    test_range_finds_a_read_cut_short()
    test_range_finds_a_wrong_byte()
    test_range_finds_a_read_past_the_end_answered_empty()
    test_range_finds_an_absent_key_answered_forbidden()
    test_range_finds_a_wrong_byte_from_get_range()
    test_range_finds_a_chunk_larger_than_asked()
    test_head_finds_a_wrong_length()
    test_head_reports_a_head_that_fails()
    test_head_finds_an_absent_key_answered()
    test_delete_finds_a_delete_of_an_absent_key_refused()
    test_delete_finds_a_deleted_key_still_listed()
    test_list_finds_a_key_left_out()
    test_list_finds_keys_out_of_order()
    test_list_finds_a_deleted_key_listed()
    test_pages_finds_a_page_longer_than_asked()
    test_pages_stops_a_listing_that_never_ends()
    test_pages_finds_a_page_size_below_one_accepted()
    test_pages_finds_a_key_deleted_between_pages_listed()
    test_a_run_reports_the_violation_its_clean_up_finds()
    test_case_names_are_the_prefixes_of_a_run()
    test_the_wrapper_passes_the_verbs_no_case_uses()
    print("[test_defects_read] PASS")
