# =============================================================================
# komira_objectstore_conformance/cases_write.mojo -- the write cases:
#   claims, create-only, identical-put and streamed.
# =============================================================================
#
# Each case writes only under the prefix it is given, which should hold
# nothing, and leaves what it wrote there (`run_suite` removes it).
#
#   claims         what a write answers is the object: its key, its size,
#                  an etag that is not empty and that `head` and the listing
#                  give back; for a whole create, a streamed one and an empty
#                  object. Catches a store whose answer is not what it holds.
#   create-only    different bytes under a used key (another first byte, one
#                  byte more, one byte less) are refused, whole and
#                  streamed, and with `If-None-Match` on the key's own etag;
#                  the key keeps its first bytes and etag. Catches an
#                  overwrite, and a refusal that wrote all the same.
#   identical-put  a create of the bytes the key holds is answered as the
#                  store declares (`IdenticalPut`), whole and streamed, and
#                  the bytes stay. Catches an answer other than declared.
#   streamed       a streamed create stores exactly its body, in chunks of 1
#                  byte up to more than the body, and an empty one; a body
#                  that fails at once, midway or in place of its end leaves
#                  nothing, and the write raises the body's own error; a
#                  source that says it wrote more than it could is refused
#                  as MALFORMED and leaves nothing.
#                  Catches a failed body kept, and its error replaced.
# =============================================================================

from objectstore.refined_store import RefinedStore
from objectstore.types import (
    ObjectMeta,
    STORE_ERR_ALREADY_EXISTS,
    STORE_ERR_MALFORMED,
    STORE_ERR_PRECONDITION,
    WritePrecondition,
)

from .bodies import PieceSource, body
from .calls import (
    LIST_ALL_KEYS,
    PAGE_BOUND,
    WRITE_CHUNK,
    answer_text,
    absent,
    create,
    create_stream,
    head_meta,
    holds,
    listed,
    path_of,
    refused_as,
    sized,
    stream_create,
    succeeded,
    walk,
    whole_create,
)
from .violation import (
    CASE_CLAIMS,
    CASE_CREATE_ONLY,
    CASE_IDENTICAL_PUT,
    CASE_STREAMED,
    IdenticalPut,
    Violation,
)


def meta(key: String, size: Int) -> ObjectMeta:
    """The meta a listing is compared by: a key and a size."""
    return ObjectMeta(key, Int64(size), String(""), Int64(-1), String(""))


# ---- claims -----------------------------------------------------------------


def claimed[S: RefinedStore](
    case_id: UInt8, store: S, call: String, key: String, answer: ObjectMeta, length: Int
) raises Violation:
    """`answer`, what a write of `length` bytes under `key` answered, is the
    object `head` then gives."""
    if answer.location != key:
        raise Violation(
            case_id, call, key, String("location ") + key, String("location ") + answer.location
        )
    if answer.size != Int64(length):
        raise Violation(
            case_id, call, key, String("size ") + String(length),
            String("size ") + String(answer.size),
        )
    if answer.etag.byte_length() == 0:
        raise Violation(case_id, call, key, String("a non-empty etag"), String("an empty etag"))
    sized(case_id, store, key, length)
    var held = head_meta(case_id, store, key)
    if held.etag != answer.etag:
        raise Violation(
            case_id, call, key, String("etag ") + held.etag + " (as head gives)",
            String("etag ") + answer.etag,
        )


def claims[S: RefinedStore](store: S, p: String) raises Violation:
    """What a write answers is the object (module header)."""
    var case_id = CASE_CLAIMS
    var whole = create(case_id, store, p + "object", body(1, 32))
    claimed(case_id, store, String("conditional_put"), p + "object", whole, 32)
    var streamed = create_stream(case_id, store, p + "streamed", body(2, 40), 7, WRITE_CHUNK)
    claimed(case_id, store, String("put_stream"), p + "streamed", streamed, 40)
    var empty = create(case_id, store, p + "empty", List[UInt8]())
    claimed(case_id, store, String("conditional_put"), p + "empty", empty, 0)
    var want = List[ObjectMeta]()
    want.append(meta(p + "empty", 0))
    want.append(meta(p + "object", 32))
    want.append(meta(p + "streamed", 40))
    listed(case_id, store, p, want)
    var got = walk(case_id, store, p, LIST_ALL_KEYS, PAGE_BOUND)
    for i in range(len(got)):
        var held = head_meta(case_id, store, got[i].location)
        if got[i].etag != held.etag:
            raise Violation(
                case_id, String("list_page"), got[i].location,
                String("etag ") + held.etag + " (as head gives)",
                String("etag ") + got[i].etag,
            )


# ---- create-only ------------------------------------------------------------


def create_only[S: RefinedStore](store: S, p: String) raises Violation:
    """Different bytes under a used key are refused (module header)."""
    var case_id = CASE_CREATE_ONLY
    var key = p + "object"
    var path = path_of(case_id, key)
    var first = body(1, 64)
    var written = create(case_id, store, key, first)
    var others = List[List[UInt8]]()
    others.append(body(2, 64))
    others.append(body(1, 65))
    others.append(body(1, 63))
    for i in range(len(others)):
        var whole = whole_create(store, path, others[i], WritePrecondition.if_none_match_star())
        refused_as(
            case_id, String("conditional_put"), key, whole, STORE_ERR_ALREADY_EXISTS,
            STORE_ERR_PRECONDITION,
        )
        holds(case_id, store, key, first)
        var source = PieceSource(others[i].copy(), 16)
        var streamed = stream_create(store, path, source, WRITE_CHUNK)
        refused_as(case_id, String("put_stream"), key, streamed, STORE_ERR_ALREADY_EXISTS, UInt8(0))
        holds(case_id, store, key, first)
    var on_etag = whole_create(
        store, path, others[0], WritePrecondition.if_none_match(written.etag)
    )
    refused_as(
        case_id, String("conditional_put"), key, on_etag, STORE_ERR_ALREADY_EXISTS,
        STORE_ERR_PRECONDITION,
    )
    holds(case_id, store, key, first)
    sized(case_id, store, key, 64)
    var held = head_meta(case_id, store, key)
    if held.etag != written.etag:
        raise Violation(
            case_id, String("head"), key, String("etag ") + written.etag + " (the first write's)",
            String("etag ") + held.etag,
        )


# ---- identical-put ----------------------------------------------------------


def identical_put[S: RefinedStore](
    store: S, p: String, identical: IdenticalPut
) raises Violation:
    """A create of the bytes the key holds is answered as declared (module
    header)."""
    var case_id = CASE_IDENTICAL_PUT
    var key = p + "object"
    var path = path_of(case_id, key)
    var first = body(3, 100)
    var written = create(case_id, store, key, first)
    var whole = whole_create(store, path, first, WritePrecondition.if_none_match_star())
    if identical.accepts():
        succeeded(case_id, String("conditional_put"), key, whole)
    else:
        refused_as(
            case_id, String("conditional_put"), key, whole, STORE_ERR_ALREADY_EXISTS,
            STORE_ERR_PRECONDITION,
        )
    holds(case_id, store, key, first)
    var source = PieceSource(first.copy(), 9)
    var streamed = stream_create(store, path, source, WRITE_CHUNK)
    if identical.accepts():
        succeeded(case_id, String("put_stream"), key, streamed)
    else:
        refused_as(case_id, String("put_stream"), key, streamed, STORE_ERR_ALREADY_EXISTS, UInt8(0))
    holds(case_id, store, key, first)
    sized(case_id, store, key, 100)
    if identical.accepts():
        return
    var held = head_meta(case_id, store, key)
    if held.etag != written.etag:
        raise Violation(
            case_id, String("head"), key, String("etag ") + written.etag + " (the first write's)",
            String("etag ") + held.etag,
        )


# ---- streamed ---------------------------------------------------------------


def stored_whole[S: RefinedStore](
    store: S, p: String, name: String, var bytes: List[UInt8], piece: Int, chunk_bytes: Int
) raises Violation:
    """A streamed create of `bytes` under `<p><name>` stores exactly them."""
    var case_id = CASE_STREAMED
    var key = p + name
    var length = len(bytes)
    var want = bytes.copy()
    _ = create_stream(case_id, store, key, bytes^, piece, chunk_bytes)
    holds(case_id, store, key, want)
    sized(case_id, store, key, length)


def failed_body[S: RefinedStore](store: S, p: String, name: String, fail_after: Int) raises Violation:
    """A streamed create whose body fails after `fail_after` bytes raises the
    body's own error and leaves nothing under `<p><name>`."""
    var case_id = CASE_STREAMED
    var key = p + name
    var path = path_of(case_id, key)
    var source = PieceSource.failing(body(4, 1000), 7, fail_after)
    var answer = stream_create(store, path, source, WRITE_CHUNK)
    var own = source.failure()
    if not answer or answer.value() != own:
        raise Violation(
            case_id, String("put_stream"), key, String("the body's own error (") + own + ")",
            answer_text(answer),
        )
    absent(case_id, store, key)


def streamed[S: RefinedStore](store: S, p: String) raises Violation:
    """Streamed creates, whole and failed (module header)."""
    var case_id = CASE_STREAMED
    stored_whole(store, p, String("whole"), body(4, 1000), 7, WRITE_CHUNK)
    stored_whole(store, p, String("one-byte-chunks"), body(5, 50), 50, 1)
    stored_whole(store, p, String("large-chunks"), body(6, 50), 50, 4096)
    stored_whole(store, p, String("empty"), List[UInt8](), 7, WRITE_CHUNK)
    failed_body(store, p, String("fails-at-once"), 0)
    failed_body(store, p, String("fails-midway"), 500)
    failed_body(store, p, String("fails-at-end"), 1000)
    var key = p + "overclaims"
    var source = PieceSource.overclaiming(body(4, 100), 7)
    var answer = stream_create(store, path_of(case_id, key), source, WRITE_CHUNK)
    refused_as(case_id, String("put_stream"), key, answer, STORE_ERR_MALFORMED, UInt8(0))
    absent(case_id, store, key)
    var want = List[ObjectMeta]()
    want.append(meta(p + "empty", 0))
    want.append(meta(p + "large-chunks", 50))
    want.append(meta(p + "one-byte-chunks", 50))
    want.append(meta(p + "whole", 1000))
    listed(case_id, store, p, want)
