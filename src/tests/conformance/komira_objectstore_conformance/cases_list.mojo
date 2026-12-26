# =============================================================================
# komira_objectstore_conformance/cases_list.mojo -- list and pages.
# =============================================================================
#
#   list   after creates, deletes, a create of other bytes after a delete and
#          of the same bytes after a delete, the listing of the prefix is
#          exactly the live keys and their sizes, in the order of their bytes
#          (`list_page`; `list_with_delimiter` promises no order), and each
#          holds its bytes; a narrower prefix (`k1`, which `k10` also starts
#          with: a prefix is a string prefix) and one that holds nothing list
#          exactly their keys. The keys are written in another order than
#          their bytes', one is empty, and one has a space and text that is
#          not ASCII, which the listing gives back as written. Catches a key
#          left out, keys out of order, and a deleted key listed.
#   pages  walking the listing with 1, 2, 3, 5 and 1000 keys a page: no page
#          holds more than asked, and the pages joined are the whole
#          listing; a page size below 1 is MALFORMED; a prefix that holds
#          nothing gives one empty last page; a key deleted between two pages
#          is not on a later one. A cursor is the store's own and is handed
#          back unchanged. Catches a long page, a listing that never ends, a
#          page size of 0 taken, and a deleted key listed.
# =============================================================================

from objectstore.refined_store import key_less
from objectstore.types import ObjectMeta, STORE_ERR_MALFORMED

from .bodies import body
from .calls import (
    ConformingStore,
    LIST_ALL_KEYS,
    create,
    holds,
    listed,
    listing_text,
    page_at,
    path_of,
    refused_as,
    remove,
    same_listing,
    sized,
    walk,
)
from .violation import CASE_LIST, CASE_PAGES, Violation


@fieldwise_init
struct Live(Copyable, Movable, Deinitable):
    """A key the list case holds, and its bytes."""

    var key: String
    var bytes: List[UInt8]


def put_live[S: ConformingStore](
    store: S, mut live: List[Live], key: String, var bytes: List[UInt8]
) raises Violation:
    """Create `key` with `bytes` and hold it as live."""
    _ = create(CASE_LIST, store, key, bytes)
    live.append(Live(key, bytes^))


def drop_live[S: ConformingStore](store: S, mut live: List[Live], key: String) raises Violation:
    """Delete `key` and hold it as gone."""
    remove(CASE_LIST, store, key)
    for i in range(len(live)):
        if live[i].key == key:
            _ = live.pop(i)
            return


def live_under(live: List[Live], prefix: String) -> List[ObjectMeta]:
    """The live keys that start with `prefix` and their sizes, in the order
    of their bytes."""
    var out = List[ObjectMeta]()
    for i in range(len(live)):
        if live[i].key.startswith(prefix):
            var m = ObjectMeta(
                live[i].key, Int64(len(live[i].bytes)), String(""), Int64(-1), String("")
            )
            var at = len(out)
            while at > 0 and key_less(m.location, out[at - 1].location):
                at -= 1
            out.insert(at, m^)
    return out^


def list_case[S: ConformingStore](store: S, p: String) raises Violation:
    """The listing of a prefix (module header)."""
    var case_id = CASE_LIST
    var live = List[Live]()
    var names = List[String]()
    var seeds = List[Int]()
    var lengths = List[Int]()
    for name in ["k2", "a/b", "a", "k10", "b", "k1", "c", "d", "e", "x y/caf\u00e9"]:
        names.append(String(name))
    for seed in [20, 21, 22, 23, 24, 25, 26, 27, 28, 29]:
        seeds.append(seed)
    for length in [2, 3, 1, 10, 0, 11, 4, 5, 6, 7]:
        lengths.append(length)
    for i in range(len(names)):
        put_live(store, live, p + names[i], body(seeds[i], lengths[i]))
    drop_live(store, live, p + "c")
    drop_live(store, live, p + "d")
    put_live(store, live, p + "d", body(30, 9))
    drop_live(store, live, p + "e")
    put_live(store, live, p + "e", body(28, 6))
    listed(case_id, store, p, live_under(live, p))
    for i in range(len(live)):
        sized(case_id, store, live[i].key, len(live[i].bytes))
        holds(case_id, store, live[i].key, live[i].bytes)
    listed(case_id, store, p + "k1", live_under(live, p + "k1"))
    listed(case_id, store, p + "none/", live_under(live, p + "none/"))


# ---- pages ------------------------------------------------------------------


comptime PAGED = 5
"""How many keys the pages case writes."""


def pages_case[S: ConformingStore](store: S, p: String) raises Violation:
    """Pages of a listing (module header)."""
    var case_id = CASE_PAGES
    var want = List[ObjectMeta]()
    for i in range(PAGED):
        var key = p + "p" + String(i)
        _ = create(case_id, store, key, body(40, i + 1))
        want.append(ObjectMeta(key, Int64(i + 1), String(""), Int64(-1), String("")))
    for max_keys in [1, 2, 3, 5, 1000]:
        var got = walk(case_id, store, p, max_keys, 2 * PAGED)
        if not same_listing(want, got):
            raise Violation(
                case_id, String("list_page"), p, listing_text(want), listing_text(got)
            )
    var p_path = path_of(case_id, p)
    var zero = Optional[String]()
    try:
        _ = store.list_page(p_path, None, 0)
    except e:
        zero = String(e)
    refused_as(case_id, String("list_page"), p, zero, STORE_ERR_MALFORMED, UInt8(0))
    var nothing = page_at(case_id, store, p + "none/", None, LIST_ALL_KEYS)
    if len(nothing.objects) != 0 or nothing.next:
        raise Violation(
            case_id, String("list_page"), p + "none/", String("an empty last page"),
            String(len(nothing.objects)) + " keys and a next cursor"
            if nothing.next else String(len(nothing.objects)) + " keys",
        )
    # Between the first page and the rest, delete a key not listed yet (p2)
    # and the last key listed: the rest must not give p2.
    var first = page_at(case_id, store, p, None, 2)
    var got = first.objects.copy()
    if len(got) == 0 or not first.next:
        raise Violation(
            case_id, String("list_page"), p, String("a first page of 1 or 2 keys and a next cursor"),
            String(len(got)) + " keys" + (String(" and a next cursor") if first.next else String("")),
        )
    remove(case_id, store, p + "p2")
    remove(case_id, store, got[len(got) - 1].location)
    var start = first.next.copy()
    for _ in range(2 * PAGED):
        var page = page_at(case_id, store, p, start, 2)
        got.extend(page.objects.copy())
        if not page.next:
            break
        start = page.next.copy()
    var after = List[ObjectMeta]()
    for i in range(PAGED):
        if i != 2:
            after.append(want[i].copy())
    if not same_listing(after, got):
        raise Violation(case_id, String("list_page"), p, listing_text(after), listing_text(got))
