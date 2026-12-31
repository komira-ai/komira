# =============================================================================
# objectstore_s3/store_types.mojo -- the values S3Store's verbs answer with
# =============================================================================
#
# The results of `S3Store`'s verbs (store.mojo) that are more than one value:
# an uploaded part, a listing page, a ranged read, a range fetch's plan and a
# suffix read, with S3's highest part number. And the two helpers the store
# and its free-function verbs (copy.mojo, delete.mojo) share: a listing's
# time in milliseconds and whether an answer failed. No sends here.
# =============================================================================

from aws_core import HttpResult, aws_is_error_status, aws_xml_body_is_error
from objectstore.coalesce import CoalescePlan
from objectstore.types import ObjectMeta


comptime S3_MAX_PART_NUMBER = 10000
"""S3's highest multipart part number; part numbers start at 1."""


@fieldwise_init
struct S3UploadedPart(Copyable, Movable, Deinitable):
    """One uploaded part of a multipart upload: its number and the ETag
    UploadPart answered."""

    var part_number: Int
    var etag: String


@fieldwise_init
struct S3ListPage(Movable, Deinitable):
    """One ListObjectsV2 page, keys decoded: its objects, its common
    prefixes, and the token of the next page ("" on the last)."""

    var objects: List[ObjectMeta]
    var common_prefixes: List[String]
    var truncated: Bool
    var next_token: String


@fieldwise_init
struct S3RangeRead(Movable, Deinitable):
    """The bytes of one ranged GetObject and the ETag it answered with ("" when
    the answer carried none)."""

    var bytes: List[UInt8]
    var etag: String


@fieldwise_init
struct S3RangePlan(Movable, Deinitable):
    """The coalesced requests of one range fetch and the ETag a HEAD answered
    while planning it ("" when no HEAD was sent)."""

    var plan: CoalescePlan
    var etag: String


@fieldwise_init
struct S3SuffixRead(Movable, Deinitable):
    """The last bytes of an object, where they start, its size, and the ETag
    the answer carried ("" when it had none)."""

    var bytes: List[UInt8]
    var offset: Int64
    var total: Int64
    var etag: String

    def into_bytes(deinit self) -> List[UInt8]:
        """The bytes, moved out (a footer window is not copied again)."""
        return self.bytes^


def _unix_ms(seconds: Optional[Float64]) -> Int64:
    if not seconds:
        return Int64(-1)
    return Int64(seconds.value() * 1000.0)


def _failed(res: HttpResult) -> Bool:
    """A failed answer: an error status, or (for every operation but
    GetObject, whose body is the object) S3's 200 whose body is an <Error>,
    which the generated send has already retried as the 500 it is."""
    return aws_is_error_status(res.status) or aws_xml_body_is_error(res.to_response())
