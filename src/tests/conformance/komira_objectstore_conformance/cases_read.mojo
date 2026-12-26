# =============================================================================
# komira_objectstore_conformance/cases_read.mojo -- range, head and delete.
# =============================================================================
#
#   range   streamed reads of an object of 1000 bytes are byte-exact for
#           every form of range (bounded, from an offset, the last n bytes,
#           none), cut at the end of the object, in chunks of at most
#           `READ_CHUNK`, and answer the meta of the object read; a range
#           that starts at the end gives no bytes and one that starts past
#           it is MALFORMED (`resolve_window`); `get_range` gives exact
#           windows inside the object; a read of an absent key is NOT_FOUND
#           for both verbs. Catches a read cut short, a wrong byte, a read
#           past the end answered, and an absent key answered otherwise.
#   head    `head` gives the length of an empty, a one-byte and a 4 KiB
#           object, and NOT_FOUND for an absent key; the empty object reads
#           as no bytes and no chunk, whole and from offset 0. Catches a
#           wrong length and a failing HEAD.
#   delete  deleting an absent key succeeds; a deleted key is gone from
#           `head`, both reads and the listing; a second delete succeeds;
#           the key can then be created again with other bytes. Catches a
#           refused delete of an absent key and a deleted key still listed.
#
# A range that starts exactly at the end gives no bytes, as objectstore's
# `resolve_window` says. A `get_range` that runs past the end is not read:
# its docstring does not say what it answers.
# =============================================================================

from objectstore.refined_store import RefinedStore
from objectstore.types import GetRange, ObjectMeta, STORE_ERR_MALFORMED, STORE_ERR_NOT_FOUND

from .bodies import Collect, body, bytes_got, same_bytes, slice_of
from .calls import (
    READ_CHUNK,
    absent,
    create,
    holds,
    listed,
    path_of,
    range_text,
    read_window,
    refused_as,
    remove,
    sized,
    stream_answer,
)
from .violation import CASE_DELETE, CASE_HEAD, CASE_RANGE, Violation


comptime OBJECT = 1000
"""The length of the object of the range case."""


@fieldwise_init
struct Probe(Copyable, Movable, Deinitable):
    """A ranged read of the range case: the range, and the bytes
    `[start, end)` of the object it must give."""

    var byte_range: Optional[GetRange]
    var start: Int
    var end: Int


def probes() raises -> List[Probe]:
    """Every read the range case makes of its object that gives bytes: whole,
    the first and the last byte, inner spans, spans cut at the end, from an
    offset (the last one at the end: no bytes), the last n bytes (n past the
    length: all of them), and no range."""
    var out = List[Probe]()
    var spans = List[Int]()
    for v in [0, OBJECT, 0, 1, OBJECT - 1, OBJECT, 1, OBJECT - 1, 123, 579, 500, OBJECT,
              500, 1500, OBJECT - 1, OBJECT - 1 + 4096]:
        spans.append(v)
    for i in range(0, len(spans), 2):
        var r = GetRange.bounded(Int64(spans[i]), Int64(spans[i + 1]))
        out.append(Probe(Optional(r), spans[i], min(spans[i + 1], OBJECT)))
    for s in [0, OBJECT - 1, OBJECT]:
        out.append(Probe(Optional(GetRange.offset(Int64(s))), s, OBJECT))
    for n in [1, OBJECT, 4096]:
        out.append(Probe(Optional(GetRange.suffix(Int64(n))), max(OBJECT - n, 0), OBJECT))
    out.append(Probe(None, 0, OBJECT))
    return out^


def past_the_end() raises -> List[GetRange]:
    """Ranges that start past the end of the object: MALFORMED."""
    var out = List[GetRange]()
    out.append(GetRange.offset(Int64(OBJECT + 1)))
    out.append(GetRange.bounded(Int64(OBJECT + 1), Int64(OBJECT + 2)))
    out.append(GetRange.bounded(Int64(5 * OBJECT), Int64(5 * OBJECT + 1)))
    return out^


def window(key: String, start: Int, end: Int) -> String:
    """`key` and the bytes `[start, end)`, as a violation shows them."""
    return key + " bytes=" + String(start) + "-" + String(end - 1)


def read_is[S: RefinedStore](
    store: S, key: String, whole: List[UInt8], written: ObjectMeta, probe: Probe
) raises Violation:
    """A streamed read of the probe's range gives its bytes of `whole` and
    answers the meta of the object."""
    var case_id = CASE_RANGE
    var shown = key + range_text(probe.byte_range)
    var read = read_window(case_id, store, key, probe.byte_range)
    var want = slice_of(whole, probe.start, probe.end)
    if not same_bytes(want, read.bytes):
        raise Violation(
            case_id, String("get_stream"), shown, String(len(want)) + " bytes",
            bytes_got(want, read.bytes),
        )
    if read.meta.size != Int64(OBJECT) or read.meta.etag != written.etag:
        raise Violation(
            case_id, String("get_stream"), shown,
            String("the meta of the object read: size ") + String(OBJECT) + ", etag "
            + written.etag,
            String("size ") + String(read.meta.size) + ", etag " + read.meta.etag,
        )


def ranged_is[S: RefinedStore](
    store: S, key: String, whole: List[UInt8], start: Int, end: Int
) raises Violation:
    """`get_range` of the bytes `[start, end)` gives exactly them."""
    var case_id = CASE_RANGE
    var path = path_of(case_id, key)
    var got: List[UInt8]
    try:
        got = store.get_range(path, Int64(start), Int64(end - start))
    except e:
        raise Violation(
            case_id, String("get_range"), window(key, start, end), String("success"), String(e)
        )
    var want = slice_of(whole, start, end)
    if not same_bytes(want, got):
        raise Violation(
            case_id, String("get_range"), window(key, start, end), String(len(want)) + " bytes",
            bytes_got(want, got),
        )


def range_case[S: RefinedStore](store: S, p: String) raises Violation:
    """Ranged reads (module header)."""
    var case_id = CASE_RANGE
    var key = p + "object"
    var path = path_of(case_id, key)
    var reads: List[Probe]
    var past: List[GetRange]
    try:
        reads = probes()
        past = past_the_end()
    except e:
        raise Violation(case_id, String("GetRange"), key, String("the suite's ranges"), String(e))
    var whole = body(5, OBJECT)
    var written = create(case_id, store, key, whole)
    for i in range(len(reads)):
        read_is(store, key, whole, written, reads[i])
    for i in range(len(past)):
        var r = Optional(past[i])
        refused_as(
            case_id, String("get_stream"), key + range_text(r), stream_answer(store, path, r),
            STORE_ERR_MALFORMED, UInt8(0),
        )
    ranged_is(store, key, whole, 0, OBJECT)
    ranged_is(store, key, whole, 0, 1)
    ranged_is(store, key, whole, OBJECT - 1, OBJECT)
    ranged_is(store, key, whole, 123, 579)
    var missing = p + "absent"
    var missing_path = path_of(case_id, missing)
    refused_as(
        case_id, String("get_stream"), missing, stream_answer(store, missing_path, None),
        STORE_ERR_NOT_FOUND, UInt8(0),
    )
    var answer = Optional[String]()
    try:
        _ = store.get_range(missing_path, Int64(0), Int64(1))
    except e:
        answer = String(e)
    refused_as(
        case_id, String("get_range"), window(missing, 0, 1), answer, STORE_ERR_NOT_FOUND, UInt8(0)
    )


# ---- head -------------------------------------------------------------------


def head_case[S: RefinedStore](store: S, p: String) raises Violation:
    """Lengths without a read (module header)."""
    var case_id = CASE_HEAD
    var names = List[String]()
    names.append(String("empty"))
    names.append(String("one"))
    names.append(String("some"))
    var lengths = List[Int]()
    lengths.append(0)
    lengths.append(1)
    lengths.append(4096)
    for i in range(len(names)):
        _ = create(case_id, store, p + names[i], body(6, lengths[i]))
    for i in range(len(names)):
        sized(case_id, store, p + names[i], lengths[i])
    var empty = p + "empty"
    var whole = read_window(case_id, store, empty, None)
    var first: Optional[GetRange]
    try:
        first = Optional(GetRange.bounded(Int64(0), Int64(1)))
    except e:
        raise Violation(case_id, String("GetRange"), empty, String("the suite's ranges"), String(e))
    var from_zero = read_window(case_id, store, empty, first)
    if len(whole.bytes) != 0 or len(from_zero.bytes) != 0:
        raise Violation(
            case_id, String("get_stream"), empty, String("0 bytes"),
            String(len(whole.bytes) + len(from_zero.bytes)) + " bytes",
        )
    var chunks = Collect()
    var empty_path = path_of(case_id, empty)
    try:
        _ = store.get_stream(empty_path, None, READ_CHUNK, chunks)
    except e:
        raise Violation(case_id, String("get_stream"), empty, String("success"), String(e))
    if chunks.chunks != 0:
        raise Violation(
            case_id, String("get_stream"), empty, String("no chunk"),
            String(chunks.chunks) + " chunks",
        )
    holds(case_id, store, empty, List[UInt8]())
    var missing = p + "absent"
    var missing_path = path_of(case_id, missing)
    var answer = Optional[String]()
    try:
        _ = store.head(missing_path)
    except e:
        answer = String(e)
    refused_as(case_id, String("head"), missing, answer, STORE_ERR_NOT_FOUND, UInt8(0))


# ---- delete -----------------------------------------------------------------


def delete_case[S: RefinedStore](store: S, p: String) raises Violation:
    """Deletes (module header)."""
    var case_id = CASE_DELETE
    var key = p + "object"
    remove(case_id, store, key)
    _ = create(case_id, store, key, body(7, 100))
    remove(case_id, store, key)
    absent(case_id, store, key)
    var path = path_of(case_id, key)
    var answer = Optional[String]()
    try:
        _ = store.get_range(path, Int64(0), Int64(1))
    except e:
        answer = String(e)
    refused_as(case_id, String("get_range"), window(key, 0, 1), answer, STORE_ERR_NOT_FOUND, UInt8(0))
    listed(case_id, store, p, List[ObjectMeta]())
    remove(case_id, store, key)
    var again = body(8, 50)
    _ = create(case_id, store, key, again)
    holds(case_id, store, key, again)
    sized(case_id, store, key, 50)
