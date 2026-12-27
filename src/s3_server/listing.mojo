# =============================================================================
# listing.mojo -- ListObjectsV2 over a store's flat, key-ordered pages
# =============================================================================
#
# THE WALK. The store lists keys under a prefix in byte order, a page at a
# time, behind its own opaque cursor (`PagedListStore.list_page`). With a
# delimiter, a key whose rest after the prefix holds the delimiter folds into
# the common prefix `prefix + rest[..delimiter]`; each common prefix is one
# entry, given once, and the keys under it after the first are skipped.
# Objects and common prefixes count alike against max-keys. Each page asked
# of the store is no longer than the entries still wanted, and one key gives
# at most one entry, so a page never runs past the last entry answered: the
# store's cursor after it is where the next listing starts.
#
# THE TOKEN. NextContinuationToken is the hex of `<n>:<cursor><skip>`: the
# store's cursor (`n` bytes) and, when the last entry was a common prefix,
# that prefix, whose keys the next page skips. A token that is not one is
# 400 InvalidArgument. StartAfter, without a token, skips every key up to and
# including it, and the whole of a common prefix it falls in (S3 lists no
# prefix that does not sort after it).
#
# THE REQUEST. prefix (default ""), delimiter (empty is none), max-keys
# (default and most 1000; 0 is an empty page; not a number, or below 0, is
# 400 InvalidArgument), continuation-token, start-after, encoding-type (only
# `url`, which percent-encodes Key, Prefix, Delimiter, StartAfter and each
# CommonPrefix as S3 does: space as `+`), fetch-owner (only false: this
# server keeps no owners).
# =============================================================================

from encoding import hex_decode, hex_encode
from objectstore.refined_store import ListCursor, PagedListStore, key_less
from objectstore.refined_store import ListPage as StoreListPage
from objectstore.types import ObjectMeta
from xml import XmlWriter

from .request import S3Query, prefix_path
from .s3_error import S3Error, store_refusal
from .xml_bodies import element, finish_document, start_root

comptime LIST_MAX_KEYS = 1000
"""The most entries one listing answers, as S3 answers."""

comptime _BAD_TOKEN = "The continuation token provided is incorrect"


def url_encode_key(text: String) -> String:
    """`text` as S3 encodes a listed name for `encoding-type=url`: letters,
    digits and `-._*/` kept, a space as `+`, every other byte `%XX`."""
    var b = text.as_bytes()
    var out = String("")
    comptime hex = "0123456789ABCDEF"
    for i in range(len(b)):
        var c = b[i]
        var keep = (
            (c >= UInt8(ord("a")) and c <= UInt8(ord("z")))
            or (c >= UInt8(ord("A")) and c <= UInt8(ord("Z")))
            or (c >= UInt8(ord("0")) and c <= UInt8(ord("9")))
            or c == UInt8(ord("-"))
            or c == UInt8(ord("."))
            or c == UInt8(ord("_"))
            or c == UInt8(ord("*"))
            or c == UInt8(ord("/"))
        )
        if keep:
            out += chr(Int(c))
        elif c == UInt8(ord(" ")):
            out += "+"
        else:
            out += "%"
            out += hex[byte = Int(c >> 4) : Int(c >> 4) + 1]
            out += hex[byte = Int(c & 15) : Int(c & 15) + 1]
    return out^


@fieldwise_init
struct ListPosition(Copyable, Movable):
    """Where a listing resumes: the store's cursor (none at the start), and
    a common prefix whose keys are skipped (empty for none)."""

    var cursor: Optional[ListCursor]
    var skip: String


def encode_token(pos: ListPosition) -> String:
    var cursor = pos.cursor.value().token if pos.cursor else String("")
    var plain = String(cursor.byte_length()) + ":" + cursor + pos.skip
    return hex_encode(Span(plain.as_bytes()))


def decode_token(token: String) raises S3Error -> ListPosition:
    var plain: String
    try:
        var raw = hex_decode(token)
        plain = String(StringSlice(from_utf8=Span(raw)))
    except:
        raise S3Error.invalid_argument(String(_BAD_TOKEN))
    var colon = plain.find(":")
    if colon < 1:
        raise S3Error.invalid_argument(String(_BAD_TOKEN))
    var n = 0
    var digits = plain.as_bytes()
    for i in range(colon):
        if digits[i] < UInt8(ord("0")) or digits[i] > UInt8(ord("9")) or i >= 9:
            raise S3Error.invalid_argument(String(_BAD_TOKEN))
        n = n * 10 + Int(digits[i]) - ord("0")
    if colon + 1 + n > plain.byte_length() or n == 0:
        raise S3Error.invalid_argument(String(_BAD_TOKEN))
    var cursor = String(plain[byte = colon + 1 : colon + 1 + n])
    var skip = String(plain[byte = colon + 1 + n :])
    return ListPosition(Optional[ListCursor](ListCursor(cursor^)), skip^)


struct ListRequest(Copyable, Movable):
    """A ListObjectsV2's parameters (module header: THE REQUEST)."""

    var prefix: String
    var delimiter: String
    var max_keys: Int
    var token: String
    var start_after: String
    var url: Bool

    def __init__(out self, query: S3Query) raises S3Error:
        self.prefix = query.value_or(String("prefix"), String(""))
        self.delimiter = query.value_or(String("delimiter"), String(""))
        self.token = query.value_or(String("continuation-token"), String(""))
        self.start_after = query.value_or(String("start-after"), String(""))
        self.max_keys = LIST_MAX_KEYS
        var mk = query.get(String("max-keys"))
        if mk:
            var text = mk.value()
            var b = text.as_bytes()
            if len(b) == 0 or len(b) > 10:
                raise _bad_max_keys()
            var n = 0
            for i in range(len(b)):
                if b[i] < UInt8(ord("0")) or b[i] > UInt8(ord("9")):
                    raise _bad_max_keys()
                n = n * 10 + Int(b[i]) - ord("0")
            if n > 2147483647:
                raise _bad_max_keys()
            self.max_keys = min(n, LIST_MAX_KEYS)
        self.url = False
        var enc = query.get(String("encoding-type"))
        if enc:
            if enc.value() != "url":
                raise S3Error.invalid_argument(String("Invalid Encoding Method specified in Request"))
            self.url = True
        var owner = query.get(String("fetch-owner"))
        if owner and owner.value() != "false":
            raise S3Error.not_implemented(String("fetch-owner: this server keeps no owners"))


def _bad_max_keys() -> S3Error:
    return S3Error.invalid_argument(String("Argument maxKeys must be an integer between 0 and 2147483647"))


struct S3ListPage(Movable):
    """What one listing answers: the objects and common prefixes, in key
    order, and where the next listing starts when there is more."""

    var objects: List[ObjectMeta]
    var prefixes: List[String]
    var next: Optional[ListPosition]

    def __init__(out self):
        self.objects = List[ObjectMeta]()
        self.prefixes = List[String]()
        self.next = Optional[ListPosition]()


def _fold(key: String, prefix: String, delimiter: String) -> String:
    """The common prefix `key` folds into, or "" (module header: THE WALK)."""
    if delimiter.byte_length() == 0 or not key.startswith(prefix):
        return String("")
    var rest = String(key[byte = prefix.byte_length() :])
    var d = rest.find(delimiter)
    if d < 0:
        return String("")
    return prefix + String(rest[byte = 0 : d + delimiter.byte_length()])


def list_walk[S: PagedListStore](store: S, req: ListRequest) raises S3Error -> S3ListPage:
    """One ListObjectsV2 page of `store` (module header: THE WALK)."""
    var page = S3ListPage()
    if req.max_keys == 0:
        return page^
    var pos = ListPosition(Optional[ListCursor](), String(""))
    var after = String("")
    if req.token.byte_length() > 0:
        pos = decode_token(req.token)
    elif req.start_after.byte_length() > 0:
        after = req.start_after
        pos.skip = _fold(after, req.prefix, req.delimiter)
    var prefix = prefix_path(req.prefix)
    var skip = pos.skip
    var cursor = pos.cursor.copy()
    var entries = 0
    while entries < req.max_keys:
        var got: StoreListPage
        try:
            got = store.list_page(prefix, cursor, req.max_keys - entries)
        except e:
            raise store_refusal(String(e), False)
        for meta in got.objects:
            var key = meta.location
            if after.byte_length() > 0 and not key_less(after, key):
                continue
            if skip.byte_length() > 0 and key.startswith(skip):
                continue
            var group = _fold(key, req.prefix, req.delimiter)
            if group.byte_length() > 0:
                page.prefixes.append(group)
                skip = group
            else:
                page.objects.append(meta.copy())
                skip = String("")
            entries += 1
        if not got.next:
            return page^
        cursor = got.next.copy()
    page.next = Optional[ListPosition](ListPosition(cursor^, skip^))
    return page^



def list_document(bucket: String, req: ListRequest, page: S3ListPage) raises -> String:
    """The ListBucketResult of `page` (module header)."""
    var w = XmlWriter()
    start_root(w, "ListBucketResult")
    element(w, "Name", bucket)
    element(w, "Prefix", _named(req.prefix, req.url))
    if req.start_after.byte_length() > 0:
        element(w, "StartAfter", _named(req.start_after, req.url))
    if req.token.byte_length() > 0:
        element(w, "ContinuationToken", req.token)
    if page.next:
        element(w, "NextContinuationToken", encode_token(page.next.value()))
    element(w, "KeyCount", String(len(page.objects) + len(page.prefixes)))
    element(w, "MaxKeys", String(req.max_keys))
    if req.delimiter.byte_length() > 0:
        element(w, "Delimiter", _named(req.delimiter, req.url))
    element(w, "IsTruncated", "true" if page.next else "false")
    for o in page.objects:
        w.start_element("Contents")
        element(w, "Key", _named(o.location, req.url))
        element(w, "ETag", o.etag)
        element(w, "Size", String(o.size))
        element(w, "StorageClass", "STANDARD")
        w.end_element()
    for p in page.prefixes:
        w.start_element("CommonPrefixes")
        element(w, "Prefix", _named(p, req.url))
        w.end_element()
    if req.url:
        element(w, "EncodingType", "url")
    w.end_element()
    return finish_document(w)


def _named(text: String, url: Bool) -> String:
    return url_encode_key(text) if url else text
