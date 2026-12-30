# =============================================================================
# tests/test_user_metadata.mojo
#   UserMetadata's rules, ContentType's rules, PutOptions on put_stream and
#   create_upload, and head answering the metadata, on every in-process
#   store.
# =============================================================================
#
# The store cases are generic over `S: RefinedStore` and run on a
# `SharedInMemoryConditionalStore` and on the FaultStore and GateStore
# wrappers over one, which keep the metadata. `LocalFsConditionalStore`
# cannot keep it, and refuses it (NOT_IMPLEMENTED) before it writes. Neither
# has a content type: both take one and write the object.
# =============================================================================

from std.testing import assert_equal, assert_false, assert_true
from std.time import perf_counter_ns

from objectstore.cas_manifest import is_not_found
from objectstore.fault_store import FaultStore
from objectstore.gate_store import GateStore
from objectstore.local_fs_conditional_store import LocalFsConditionalStore
from objectstore.path import Path
from objectstore.refined_store import ChunkSource, CompletedPart, RefinedStore
from objectstore.shared_in_memory_conditional_store import SharedInMemoryConditionalStore
from objectstore.types import (
    ObjectMeta,
    STORE_ERR_ALREADY_EXISTS,
    STORE_ERR_MALFORMED,
    STORE_ERR_NOT_IMPLEMENTED,
    StoreError,
    WritePrecondition,
)
from objectstore.user_metadata import ContentType, PutOptions, USER_METADATA_MAX_BYTES, UserMetadata
from runtime_paths import test_tmpdir


struct Body(ChunkSource, Movable):
    """A body of `data`, 3 bytes per read."""

    var data: List[UInt8]
    var at: Int

    def __init__(out self, var data: List[UInt8]):
        self.data = data^
        self.at = 0

    def read_chunk[o: Origin[mut=True]](mut self, dst: Span[UInt8, o]) raises -> Int:
        var n = min(3, min(len(dst), len(self.data) - self.at))
        for i in range(n):
            dst[i] = self.data[self.at + i]
        self.at += n
        return n


def bytes_of(s: String) -> List[UInt8]:
    var out = List[UInt8]()
    out.extend(Span(s.as_bytes()))
    return out^


def kind(e: Error) -> Int:
    return Int(StoreError.kind_of(String(e)))


def token(value: String) raises -> UserMetadata:
    """The metadata a writer names its PUT with: a write token, set under a
    mixed-case key, and an origin."""
    var m = UserMetadata()
    m.set("Write-Token", value)
    m.set("origin", "upstream")
    return m^


def with_byte(text: String, b: UInt8) -> String:
    """`text` followed by the one byte `b` (below 0x80)."""
    var out = bytes_of(text)
    out.append(b)
    return String(unsafe_from_utf8=Span(out))


def refusal(key: String, value: String) raises -> String:
    """The text `UserMetadata.set(key, value)` raises on empty metadata, or
    "" when it takes the entry."""
    var m = UserMetadata()
    try:
        m.set(key, value)
    except e:
        assert_equal(len(m), 0)
        return String(e)
    return String("")


# ---- UserMetadata ------------------------------------------------------------


def test_a_key_is_kept_lower_case_and_read_in_any_case() raises:
    var m = UserMetadata()
    assert_true(m.is_empty())
    m.set("Write-Token", "w-1")
    assert_equal(len(m), 1)
    assert_equal(m.key_at(0), String("write-token"))
    assert_equal(m.value_at(0), String("w-1"))
    assert_equal(m.get("WRITE-TOKEN").value(), String("w-1"))
    assert_false(Bool(m.get("other")))
    # A key that differs only in case is the same key: its value is replaced.
    m.set("write-TOKEN", "w-2")
    assert_equal(len(m), 1)
    assert_equal(m.get("write-token").value(), String("w-2"))


def test_keys_are_in_key_order_whatever_order_they_were_set_in() raises:
    var a = UserMetadata()
    a.set("b", "2")
    a.set("a", "1")
    a.set("c", "3")
    assert_equal(a.key_at(0), String("a"))
    assert_equal(a.key_at(1), String("b"))
    assert_equal(a.key_at(2), String("c"))
    var b = UserMetadata()
    b.set("C", "3")
    b.set("a", "1")
    b.set("B", "2")
    assert_true(a == b)
    b.set("b", "two")
    assert_true(a != b)
    var c = UserMetadata()
    c.set("a", "1")
    assert_true(a != c)


def test_a_key_s3_cannot_send_is_refused_naming_it() raises:
    assert_equal(refusal("", "v"), String("StoreError[MALFORMED] user metadata: a key is empty"))
    assert_equal(
        refusal("write token", "v"),
        String("StoreError[MALFORMED] user metadata key 'write token': the byte 0x20 at 5 cannot be in a header name"),
    )
    assert_equal(
        refusal("a:b", "v"),
        String("StoreError[MALFORMED] user metadata key 'a:b': the byte 0x3a at 1 cannot be in a header name"),
    )
    assert_equal(
        refusal("café", "v"),
        String("StoreError[MALFORMED] user metadata key 'café': the byte 0xc3 at 3 cannot be in a header name"),
    )
    # Every header-name mark is a key character.
    assert_equal(refusal("a!#$%&'*+-.^_`|~Z9", "v"), String(""))


def test_a_value_s3_would_refuse_or_change_is_refused_naming_its_key() raises:
    assert_equal(
        refusal("k", "line\nbreak"),
        String("StoreError[MALFORMED] user metadata key 'k': the value has the byte 0x0a at 4; a value is printable US-ASCII and tab"),
    )
    assert_equal(kind(Error(refusal("k", with_byte("del", 0x7F)))), Int(STORE_ERR_MALFORMED))
    assert_equal(kind(Error(refusal("k", with_byte("nul", 0x00)))), Int(STORE_ERR_MALFORMED))
    assert_equal(kind(Error(refusal("k", "été"))), Int(STORE_ERR_MALFORMED))
    assert_equal(
        refusal("k", " lead"),
        String("StoreError[MALFORMED] user metadata key 'k': the value begins or ends with a space or a tab, which HTTP drops"),
    )
    assert_equal(kind(Error(refusal("k", "trail\t"))), Int(STORE_ERR_MALFORMED))
    assert_equal(kind(Error(refusal("k", "\tlead"))), Int(STORE_ERR_MALFORMED))
    assert_equal(kind(Error(refusal("k", "trail "))), Int(STORE_ERR_MALFORMED))
    # Empty, inner space and tab, and every printable mark are taken.
    assert_equal(refusal("k", ""), String(""))
    assert_equal(refusal("k", "a b\tc"), String(""))
    assert_equal(refusal("k", "!\"#$%&'()*+,-./:;<=>?@[\\]^_`{|}~"), String(""))


def test_a_read_keeps_what_its_answer_held() raises:
    """`set_answered` takes an entry `set` refuses, as a store's read of
    another writer's object must, lower-casing its key."""
    var m = UserMetadata()
    var big = String("v") * (USER_METADATA_MAX_BYTES + 1)
    m.set_answered("Big", big)
    m.set_answered("Spaced", " padded ")
    assert_equal(m.key_at(0), String("big"))
    assert_equal(m.get("big").value(), big)
    assert_equal(m.get("spaced").value(), String(" padded "))
    m.set_answered("BIG", "small")
    assert_equal(len(m), 2)
    assert_equal(m.get("big").value(), String("small"))


def test_the_keys_and_values_are_held_to_s3s_limit() raises:
    var m = UserMetadata()
    # "k" and a value of 2047 bytes: exactly the limit.
    m.set("k", String("v") * (USER_METADATA_MAX_BYTES - 1))
    assert_equal(m.byte_size(), USER_METADATA_MAX_BYTES)
    var refused = String("")
    try:
        m.set("x", "")
    except e:
        refused = String(e)
    assert_equal(
        refused,
        String("StoreError[MALFORMED] user metadata key 'x': the keys and values would come to 2049 bytes, past S3's limit of 2048"),
    )
    assert_equal(len(m), 1)
    # A replaced value counts in place of the old one.
    m.set("K", String("v") * (USER_METADATA_MAX_BYTES - 2))
    m.set("x", "")
    assert_equal(m.byte_size(), USER_METADATA_MAX_BYTES)
    var over = UserMetadata()
    over.set("k", "1")
    try:
        over.set("k", String("v") * USER_METADATA_MAX_BYTES)
        raise Error("a value past the limit was taken")
    except e:
        assert_equal(kind(e), Int(STORE_ERR_MALFORMED))
    assert_equal(over.get("k").value(), String("1"))


def test_no_option_names_no_metadata() raises:
    assert_true(PutOptions().user_metadata.is_empty())
    assert_equal(PutOptions(user_metadata=token("w")).user_metadata.get("write-token").value(), String("w"))
    var meta = ObjectMeta(String("k"), Int64(1), String("e"), Int64(-1), String(""))
    assert_true(meta.user_metadata.is_empty())


def test_not_implemented_is_a_kind_of_its_own() raises:
    var e = StoreError.not_implemented(String("no metadata here"))
    assert_true(e.is_not_implemented())
    assert_false(e.is_retryable())
    assert_equal(e.http_status, 501)
    assert_equal(String(e.to_error()), String("StoreError[NOT_IMPLEMENTED] no metadata here status=501"))
    assert_equal(Int(StoreError.kind_of(String(e.to_error()))), Int(STORE_ERR_NOT_IMPLEMENTED))


# ---- ContentType -------------------------------------------------------------


def type_refusal(text: String) raises -> String:
    """The text `ContentType(text)` raises, or "" when it takes it."""
    try:
        _ = ContentType(text)
    except e:
        return String(e)
    return String("")


def test_a_content_type_is_kept_as_its_text() raises:
    var octets = ContentType("application/octet-stream")
    assert_equal(octets.text(), String("application/octet-stream"))
    # Not parsed as a media type: parameters, an inner space and tab, and any
    # printable mark are taken as they are.
    assert_equal(ContentType("text/plain; charset=utf-8").text(), String("text/plain; charset=utf-8"))
    assert_equal(type_refusal("a b\tc"), String(""))
    assert_equal(type_refusal("!\"#$%&'()*+,-./:;<=>?@[\\]^_`{|}~"), String(""))
    assert_equal(type_refusal("x"), String(""))
    assert_true(octets == ContentType("application/octet-stream"))
    assert_true(octets != ContentType("application/Octet-Stream"))
    assert_false(octets != ContentType("application/octet-stream"))


def test_a_content_type_a_header_cannot_carry_is_refused() raises:
    assert_equal(type_refusal(""), String("StoreError[MALFORMED] content type: it is empty"))
    assert_equal(
        type_refusal("text/plain\r\nX-Amz-Meta-A: b"),
        String("StoreError[MALFORMED] content type: the value has the byte 0x0d at 10; a value is printable US-ASCII and tab"),
    )
    assert_equal(
        type_refusal("text/été"),
        String("StoreError[MALFORMED] content type: the value has the byte 0xc3 at 5; a value is printable US-ASCII and tab"),
    )
    assert_equal(kind(Error(type_refusal(with_byte("a/b", 0x7F)))), Int(STORE_ERR_MALFORMED))
    assert_equal(kind(Error(type_refusal(with_byte("a/b", 0x00)))), Int(STORE_ERR_MALFORMED))
    assert_equal(
        type_refusal(" text/plain"),
        String("StoreError[MALFORMED] content type: the value begins or ends with a space or a tab, which HTTP drops"),
    )
    assert_equal(kind(Error(type_refusal("text/plain\t"))), Int(STORE_ERR_MALFORMED))
    assert_equal(kind(Error(type_refusal("\ttext/plain"))), Int(STORE_ERR_MALFORMED))
    assert_equal(kind(Error(type_refusal("text/plain "))), Int(STORE_ERR_MALFORMED))
    assert_equal(kind(Error(type_refusal(" "))), Int(STORE_ERR_MALFORMED))


def test_the_options_name_a_content_type_only_when_given() raises:
    assert_false(Bool(PutOptions().content_type))
    assert_false(Bool(PutOptions(user_metadata=token("w")).content_type))
    var typed = PutOptions(content_type=ContentType("application/octet-stream"))
    assert_equal(typed.content_type.value().text(), String("application/octet-stream"))
    assert_true(typed.user_metadata.is_empty())
    var both = PutOptions(user_metadata=token("w"), content_type=ContentType("text/csv"))
    assert_equal(both.content_type.value().text(), String("text/csv"))
    assert_true(both.user_metadata == token("w"))


def a_store_takes_a_content_type_and_writes[S: RefinedStore](store: S, key: String) raises:
    """A write that names a content type on a store that has none: the
    object is written (its metadata kept or refused as it would be without
    one), and an upload created with one completes."""
    var body = Body(bytes_of("typed"))
    var opts = PutOptions(content_type=ContentType("application/octet-stream"))
    _ = store.put_stream(Path.parse(key), WritePrecondition.none(), 4, body, opts)
    assert_equal(store.head(Path.parse(key)).size, Int64(5))
    var path = Path.parse(key + "-parts")
    var upload = store.create_upload(path, PutOptions(content_type=ContentType("text/plain")))
    var part = Body(bytes_of("abc"))
    var etag = store.upload_part(path, upload, 1, 4, part)
    var parts = List[CompletedPart]()
    parts.append(CompletedPart(1, etag))
    _ = store.complete_upload(path, upload, parts, WritePrecondition.none())
    assert_equal(store.head(path).size, Int64(3))


def test_the_in_process_stores_take_a_content_type_and_write() raises:
    a_store_takes_a_content_type_and_writes(SharedInMemoryConditionalStore(), "ct/mem")
    var with_meta = SharedInMemoryConditionalStore()
    var body = Body(bytes_of("both"))
    var opts = PutOptions(user_metadata=token("w-ct"), content_type=ContentType("text/plain"))
    _ = with_meta.put_stream(Path.parse("ct/both"), WritePrecondition.none(), 4, body, opts)
    assert_true(with_meta.head(Path.parse("ct/both")).user_metadata == token("w-ct"))
    var root = test_tmpdir() + "/content_type_local"
    a_store_takes_a_content_type_and_writes(LocalFsConditionalStore(root^), "ct/local")


# ---- the stores that keep it -------------------------------------------------


def put_with[S: RefinedStore](
    store: S, key: String, data: String, meta: UserMetadata, precond: WritePrecondition = WritePrecondition.none()
) raises -> ObjectMeta:
    var body = Body(bytes_of(data))
    return store.put_stream(Path.parse(key), precond, 4, body, PutOptions(user_metadata=meta.copy()))


def a_put_stream_keeps_its_metadata[S: RefinedStore](store: S) raises:
    _ = put_with(store, "um/put", "hello", token("w-1"))
    var meta = store.head(Path.parse("um/put"))
    assert_true(meta.user_metadata == token("w-1"))
    assert_equal(meta.user_metadata.key_at(1), String("write-token"))
    assert_equal(meta.size, Int64(5))


def a_multipart_upload_keeps_the_metadata_it_was_created_with[S: RefinedStore](store: S) raises:
    var path = Path.parse("um/parts")
    var upload = store.create_upload(path, PutOptions(user_metadata=token("w-2")))
    var b1 = Body(bytes_of("abc"))
    var e1 = store.upload_part(path, upload, 1, 4, b1)
    var b2 = Body(bytes_of("def"))
    var e2 = store.upload_part(path, upload, 2, 4, b2)
    var parts = List[CompletedPart]()
    parts.append(CompletedPart(1, e1))
    parts.append(CompletedPart(2, e2))
    _ = store.complete_upload(path, upload, parts, WritePrecondition.none())
    var meta = store.head(path)
    assert_true(meta.user_metadata == token("w-2"))
    assert_equal(meta.size, Int64(6))


def a_write_that_names_none_leaves_none[S: RefinedStore](store: S) raises:
    _ = put_with(store, "um/over", "first", token("w-3"))
    var body = Body(bytes_of("second"))
    _ = store.put_stream(Path.parse("um/over"), WritePrecondition.none(), 4, body)
    assert_true(store.head(Path.parse("um/over")).user_metadata.is_empty())
    _ = put_with(store, "um/over", "third", token("w-4"))
    _ = store.put(Path.parse("um/over"), bytes_of("fourth"))
    assert_true(store.head(Path.parse("um/over")).user_metadata.is_empty())
    var upload = store.create_upload(Path.parse("um/over"))
    var b = Body(bytes_of("fifth"))
    var etag = store.upload_part(Path.parse("um/over"), upload, 1, 4, b)
    var parts = List[CompletedPart]()
    parts.append(CompletedPart(1, etag))
    _ = put_with(store, "um/over", "sixth", token("w-5"))
    _ = store.complete_upload(Path.parse("um/over"), upload, parts, WritePrecondition.none())
    assert_true(store.head(Path.parse("um/over")).user_metadata.is_empty())


def a_refused_write_leaves_the_metadata_held[S: RefinedStore](store: S) raises:
    _ = put_with(store, "um/held", "first", token("w-6"))
    var k = 0
    try:
        _ = put_with(store, "um/held", "second", token("w-7"), WritePrecondition.if_none_match_star())
    except e:
        k = kind(e)
    assert_equal(k, Int(STORE_ERR_ALREADY_EXISTS))
    assert_true(store.head(Path.parse("um/held")).user_metadata == token("w-6"))


def a_copy_has_the_sources_metadata[S: RefinedStore](store: S) raises:
    var src = put_with(store, "um/src", "copied", token("w-8"))
    _ = store.copy_object(Path.parse("um/src"), src.etag, Path.parse("um/dst"))
    assert_true(store.head(Path.parse("um/dst")).user_metadata == token("w-8"))


def a_listing_carries_no_metadata[S: RefinedStore](store: S) raises:
    _ = put_with(store, "um/list/a", "a", token("w-9"))
    var page = store.list_page(Path.parse("um/list/"), None, 10)
    assert_equal(len(page.objects), 1)
    assert_true(page.objects[0].user_metadata.is_empty())


def keeps_all[S: RefinedStore](store: S) raises:
    a_put_stream_keeps_its_metadata(store)
    a_multipart_upload_keeps_the_metadata_it_was_created_with(store)
    a_write_that_names_none_leaves_none(store)
    a_refused_write_leaves_the_metadata_held(store)
    a_copy_has_the_sources_metadata(store)
    a_listing_carries_no_metadata(store)


def test_the_in_memory_store_and_its_wrappers_keep_the_metadata() raises:
    keeps_all(SharedInMemoryConditionalStore())
    keeps_all(FaultStore[SharedInMemoryConditionalStore](SharedInMemoryConditionalStore()))
    keeps_all(GateStore[SharedInMemoryConditionalStore](SharedInMemoryConditionalStore()))


# ---- a store that cannot keep it ---------------------------------------------


def test_the_local_store_refuses_metadata_by_name_and_writes_nothing() raises:
    var root = test_tmpdir() + "/user_metadata_" + String(UInt64(perf_counter_ns()))
    var store = LocalFsConditionalStore(root^)
    var refused = String("")
    try:
        _ = put_with(store, "um/local", "bytes", token("w"))
    except e:
        refused = String(e)
    assert_equal(
        refused,
        String(
            "StoreError[NOT_IMPLEMENTED] LocalFsConditionalStore.put_stream: a local store cannot keep"
            " user metadata; nothing was written for um/local status=501"
        ),
    )
    var absent = False
    try:
        _ = store.head(Path.parse("um/local"))
    except e:
        absent = is_not_found(String(e))
    assert_true(absent)
    var upload_refused = String("")
    try:
        _ = store.create_upload(Path.parse("um/local"), PutOptions(user_metadata=token("w")))
    except e:
        upload_refused = String(e)
    assert_equal(
        upload_refused,
        String(
            "StoreError[NOT_IMPLEMENTED] LocalFsConditionalStore.create_upload: a local store cannot keep"
            " user metadata; nothing was written for um/local status=501"
        ),
    )
    # No metadata named: the write is the one it always was, and head
    # answers none.
    _ = put_with(store, "um/local", "bytes", UserMetadata())
    var meta = store.head(Path.parse("um/local"))
    assert_equal(meta.size, Int64(5))
    assert_true(meta.user_metadata.is_empty())
    _ = store.create_upload(Path.parse("um/local"), PutOptions())


def main() raises:
    test_a_key_is_kept_lower_case_and_read_in_any_case()
    test_keys_are_in_key_order_whatever_order_they_were_set_in()
    test_a_key_s3_cannot_send_is_refused_naming_it()
    test_a_value_s3_would_refuse_or_change_is_refused_naming_its_key()
    test_a_read_keeps_what_its_answer_held()
    test_the_keys_and_values_are_held_to_s3s_limit()
    test_no_option_names_no_metadata()
    test_not_implemented_is_a_kind_of_its_own()
    test_a_content_type_is_kept_as_its_text()
    test_a_content_type_a_header_cannot_carry_is_refused()
    test_the_options_name_a_content_type_only_when_given()
    test_the_in_process_stores_take_a_content_type_and_write()
    test_the_in_memory_store_and_its_wrappers_keep_the_metadata()
    test_the_local_store_refuses_metadata_by_name_and_writes_nothing()
    print("[test_user_metadata] PASS")
