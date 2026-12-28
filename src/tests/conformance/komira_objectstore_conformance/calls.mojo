# =============================================================================
# komira_objectstore_conformance/calls.mojo -- the store calls the cases
#   make, each turning a wrong answer into a `Violation` that names it.
# =============================================================================
#
# A refusal is read by its kind: the `StoreError[<KIND>]` token the refining
# verbs raise, else the not-found and precondition texts the older verbs
# (`head`, `get`, `get_range`, `conditional_put`, `delete`) raise, read with
# objectstore's own `is_not_found` and `is_precondition`.
#
# What each verb must answer is what its docstring in objectstore says
# (store.mojo, refined_store.mojo); a case asks no more of a verb than that.
# =============================================================================

from objectstore.cas_manifest import is_not_found, is_precondition
from objectstore.path import Path
from objectstore.refined_store import ListCursor, PagedListStore, StreamingStore
from objectstore.store import CloneableConditionalWriteStore
from objectstore.types import (
    GetRange,
    ObjectMeta,
    STORE_ERR_NOT_FOUND,
    STORE_ERR_PRECONDITION,
    StoreError,
    WritePrecondition,
)

from .bodies import Collect, PieceSource, bytes_got, same_bytes
from .violation import Violation


comptime ConformingStore = CloneableConditionalWriteStore & PagedListStore & StreamingStore
"""What a store the suite measures must be: the verbs its cases call
(the conditional and whole-object verbs, `clone` for the race, the streamed
get and put, and the paged listing). A `RefinedStore` is one; so is a store
that has those verbs and not yet multipart, copy or `delete_if_match`."""


comptime READ_CHUNK = 64
"""The `chunk_bytes` of every streamed read: a sink must get no larger
chunk."""

comptime WRITE_CHUNK = 16
"""The `chunk_bytes` of a streamed write, unless a case says otherwise."""

comptime PAGE_BOUND = 100
"""The most pages a whole listing may take: a listing that has not ended by
then is reported, so a store that never ends one cannot hang the suite."""

comptime LIST_ALL_KEYS = 1000
"""The `max_keys` of a whole listing."""

comptime SUCCESS = "success"
"""What a call that had to fail is reported to have done when it did not."""


def refusal_of(text: String) -> UInt8:
    """The kind of refusal a raised store error's text is: its `StoreError`
    kind, else NOT_FOUND or PRECONDITION by the texts the older verbs raise,
    else 0."""
    var kind = StoreError.kind_of(text)
    if kind != 0:
        return kind
    if is_not_found(text):
        return STORE_ERR_NOT_FOUND
    if is_precondition(text):
        return STORE_ERR_PRECONDITION
    return UInt8(0)


def refusal_text(a: UInt8, b: UInt8) -> String:
    """`a refusal (A)`, or `a refusal (A or B)` when `b` is a kind."""
    var text = String("a refusal (") + StoreError.kind_name(a)
    if b != 0:
        text += String(" or ") + StoreError.kind_name(b)
    return text + ")"


def answer_text(answer: Optional[String]) -> String:
    """`success` for no error, else the error's text."""
    if answer:
        return answer.value()
    return String(SUCCESS)


def refused_as(
    case_id: UInt8, call: String, key: String, answer: Optional[String], a: UInt8, b: UInt8
) raises Violation:
    """The call had to be refused as `a` (or as `b`, when `b` is a kind)."""
    if answer:
        var kind = refusal_of(answer.value())
        if kind == a or (b != 0 and kind == b):
            return
    raise Violation(case_id, call, key, refusal_text(a, b), answer_text(answer))


def succeeded(case_id: UInt8, call: String, key: String, answer: Optional[String]) raises Violation:
    """The call had to succeed."""
    if answer:
        raise Violation(case_id, call, key, String(SUCCESS), answer.value())


def range_text(byte_range: Optional[GetRange]) -> String:
    """A range as an HTTP `Range` header writes it (`bytes=0-9`, `bytes=5-`,
    `bytes=-3`), after a space; nothing for no range."""
    if not byte_range:
        return String("")
    var r = byte_range.value()
    if r.is_suffix():
        return String(" bytes=-") + String(r.suffix_n())
    if r.is_bounded():
        return (
            String(" bytes=") + String(r.bounded_start()) + "-" + String(r.bounded_end() - 1)
        )
    return String(" bytes=") + String(r.offset_start()) + "-"


def path_of(case_id: UInt8, key: String) raises Violation -> Path:
    """The path of a key the case builds: a root that makes it no path is a
    violation of the run, named as such."""
    try:
        return Path.parse(key)
    except e:
        raise Violation(case_id, String("Path.parse"), key, String("a key"), String(e))


# ---- writes -----------------------------------------------------------------


def whole_create[S: ConformingStore](
    store: S, path: Path, bytes: List[UInt8], precond: WritePrecondition
) -> Optional[String]:
    """The answer of a whole `conditional_put`: none, or the error."""
    try:
        _ = store.conditional_put(path, bytes, precond)
    except e:
        return String(e)
    return None


def stream_create[S: ConformingStore](
    store: S, path: Path, mut source: PieceSource, chunk_bytes: Int
) -> Optional[String]:
    """The answer of a create-only `put_stream` from `source`."""
    try:
        _ = store.put_stream(path, WritePrecondition.if_none_match_star(), chunk_bytes, source)
    except e:
        return String(e)
    return None


def create[S: ConformingStore](
    case_id: UInt8, store: S, key: String, bytes: List[UInt8]
) raises Violation -> ObjectMeta:
    """A create-only `conditional_put` that must succeed; its answer."""
    var path = path_of(case_id, key)
    try:
        return store.conditional_put(path, bytes, WritePrecondition.if_none_match_star())
    except e:
        raise Violation(case_id, String("conditional_put"), key, String(SUCCESS), String(e))


def create_stream[S: ConformingStore](
    case_id: UInt8, store: S, key: String, var bytes: List[UInt8], piece: Int, chunk_bytes: Int
) raises Violation -> ObjectMeta:
    """A create-only `put_stream` of `bytes`, given `piece` bytes per read,
    that must succeed; its answer."""
    var path = path_of(case_id, key)
    var source = PieceSource(bytes^, piece)
    try:
        return store.put_stream(
            path, WritePrecondition.if_none_match_star(), chunk_bytes, source
        )
    except e:
        raise Violation(case_id, String("put_stream"), key, String(SUCCESS), String(e))


def remove[S: ConformingStore](case_id: UInt8, store: S, key: String) raises Violation:
    """A `delete` that must succeed."""
    var path = path_of(case_id, key)
    try:
        store.delete(path)
    except e:
        raise Violation(case_id, String("delete"), key, String(SUCCESS), String(e))


# ---- reads ------------------------------------------------------------------


struct WindowRead(Movable, Deinitable):
    """What a streamed read gave: the bytes, and the meta it answered."""

    var bytes: List[UInt8]
    var meta: ObjectMeta

    def __init__(out self, var bytes: List[UInt8], var meta: ObjectMeta):
        self.bytes = bytes^
        self.meta = meta^


def read_window[S: ConformingStore](
    case_id: UInt8, store: S, key: String, byte_range: Optional[GetRange]
) raises Violation -> WindowRead:
    """A streamed read of `byte_range` of `key` that must succeed in chunks
    of at most `READ_CHUNK` bytes."""
    var path = path_of(case_id, key)
    var shown = key + range_text(byte_range)
    var sink = Collect()
    var meta: ObjectMeta
    try:
        meta = store.get_stream(path, byte_range, READ_CHUNK, sink)
    except e:
        raise Violation(case_id, String("get_stream"), shown, String(SUCCESS), String(e))
    if sink.largest > READ_CHUNK:
        raise Violation(
            case_id,
            String("get_stream"),
            shown,
            String("chunks of at most ") + String(READ_CHUNK) + " bytes",
            String("a chunk of ") + String(sink.largest) + " bytes",
        )
    return WindowRead(sink.bytes.copy(), meta^)


def stream_answer[S: ConformingStore](
    store: S, path: Path, byte_range: Optional[GetRange]
) -> Optional[String]:
    """The answer of a streamed read whose bytes do not matter."""
    var sink = Collect()
    try:
        _ = store.get_stream(path, byte_range, READ_CHUNK, sink)
    except e:
        return String(e)
    return None


def head_meta[S: ConformingStore](case_id: UInt8, store: S, key: String) raises Violation -> ObjectMeta:
    """A `head` that must succeed."""
    var path = path_of(case_id, key)
    try:
        return store.head(path)
    except e:
        raise Violation(case_id, String("head"), key, String(SUCCESS), String(e))


def holds[S: ConformingStore](
    case_id: UInt8, store: S, key: String, want: List[UInt8]
) raises Violation:
    """`key` holds exactly `want`, read whole as a stream, with `get`, and
    (when not empty) with `get_range` over its length."""
    var streamed = read_window(case_id, store, key, None)
    if not same_bytes(want, streamed.bytes):
        raise Violation(
            case_id, String("get_stream"), key, String(len(want)) + " bytes",
            bytes_got(want, streamed.bytes),
        )
    var path = path_of(case_id, key)
    var whole: List[UInt8]
    try:
        whole = store.get(path)
    except e:
        raise Violation(case_id, String("get"), key, String(SUCCESS), String(e))
    if not same_bytes(want, whole):
        raise Violation(
            case_id, String("get"), key, String(len(want)) + " bytes", bytes_got(want, whole)
        )
    if len(want) == 0:
        return
    var shown = key + " bytes=0-" + String(len(want) - 1)
    var ranged: List[UInt8]
    try:
        ranged = store.get_range(path, Int64(0), Int64(len(want)))
    except e:
        raise Violation(case_id, String("get_range"), shown, String(SUCCESS), String(e))
    if not same_bytes(want, ranged):
        raise Violation(
            case_id, String("get_range"), shown, String(len(want)) + " bytes",
            bytes_got(want, ranged),
        )


def sized[S: ConformingStore](case_id: UInt8, store: S, key: String, want: Int) raises Violation:
    """`head` gives `want` bytes for `key`."""
    var meta = head_meta(case_id, store, key)
    if meta.size != Int64(want):
        raise Violation(
            case_id, String("head"), key, String("size ") + String(want),
            String("size ") + String(meta.size),
        )


def absent[S: ConformingStore](case_id: UInt8, store: S, key: String) raises Violation:
    """`key` holds nothing: `head` and a streamed read are NOT_FOUND."""
    var path = path_of(case_id, key)
    var answer = Optional[String]()
    try:
        _ = store.head(path)
    except e:
        answer = String(e)
    refused_as(case_id, String("head"), key, answer, STORE_ERR_NOT_FOUND, UInt8(0))
    refused_as(
        case_id, String("get_stream"), key, stream_answer(store, path, None),
        STORE_ERR_NOT_FOUND, UInt8(0),
    )


# ---- listings ---------------------------------------------------------------


def listing_text(metas: List[ObjectMeta]) -> String:
    """`<key> (<n> bytes)` for each object, joined by `, `; `no keys` for
    none."""
    if len(metas) == 0:
        return String("no keys")
    var text = String("")
    for i in range(len(metas)):
        if i > 0:
            text += ", "
        text += metas[i].location + " (" + String(metas[i].size) + " bytes)"
    return text^


def same_listing(a: List[ObjectMeta], b: List[ObjectMeta]) -> Bool:
    """True iff `a` and `b` hold the same keys with the same sizes, in the
    same order."""
    if len(a) != len(b):
        return False
    for i in range(len(a)):
        if a[i].location != b[i].location or a[i].size != b[i].size:
            return False
    return True


def page_at[S: ConformingStore](
    case_id: UInt8, store: S, prefix: String, start: Optional[ListCursor], max_keys: Int
) raises Violation -> ListPageRead:
    """One `list_page` that must succeed, and hold at most `max_keys`."""
    var path = path_of(case_id, prefix)
    var objects: List[ObjectMeta]
    var next: Optional[ListCursor]
    try:
        var page = store.list_page(path, start, max_keys)
        objects = page.objects.copy()
        next = page.next.copy()
    except e:
        raise Violation(case_id, String("list_page"), prefix, String(SUCCESS), String(e))
    if len(objects) > max_keys:
        raise Violation(
            case_id, String("list_page"), prefix,
            String("at most ") + String(max_keys) + " keys on a page",
            String(len(objects)) + " keys",
        )
    return ListPageRead(objects^, next^)


struct ListPageRead(Movable, Deinitable):
    """A page a listing gave: its objects and the cursor of the next."""

    var objects: List[ObjectMeta]
    var next: Optional[ListCursor]

    def __init__(out self, var objects: List[ObjectMeta], var next: Optional[ListCursor]):
        self.objects = objects^
        self.next = next^


def walk[S: ConformingStore](
    case_id: UInt8, store: S, prefix: String, max_keys: Int, bound: Int
) raises Violation -> List[ObjectMeta]:
    """Every object under `prefix`, page by page with `max_keys` a page,
    joined; a listing that has not ended after `bound` pages is a
    violation."""
    var got = List[ObjectMeta]()
    var start = Optional[ListCursor]()
    for _ in range(bound):
        var page = page_at(case_id, store, prefix, start, max_keys)
        got.extend(page.objects.copy())
        if not page.next:
            return got^
        start = page.next.copy()
    raise Violation(
        case_id, String("list_page"), prefix,
        String("a last page within ") + String(bound) + " pages",
        String("a next cursor after ") + String(bound) + " pages",
    )


def listed[S: ConformingStore](
    case_id: UInt8, store: S, prefix: String, want: List[ObjectMeta]
) raises Violation:
    """The whole listing of `prefix` is exactly `want` (keys and sizes, in
    order)."""
    var got = walk(case_id, store, prefix, LIST_ALL_KEYS, PAGE_BOUND)
    if not same_listing(want, got):
        raise Violation(
            case_id, String("list_page"), prefix, listing_text(want), listing_text(got)
        )
