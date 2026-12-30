# =============================================================================
# objectstore_s3/s3_metadata.mojo -- user metadata as S3 sends and answers it,
# and the content type a write names
# =============================================================================
#
# objectstore's `UserMetadata` holds only what S3 takes (lower-case header-name
# keys, printable US-ASCII values, at most 2 KiB), so a write sends it as it is:
# the generated aws_s3 requests' `metadata` map, which their builders send as
# `x-amz-meta-<key>` headers. A HeadObject answer's `metadata` map (aws_core's
# `aws_prefix_headers` of `x-amz-meta-`) is read back into one as it came, keys
# lower-cased (`UserMetadata.set_answered`): an object another writer made may
# hold an entry objectstore would refuse to write, and its HEAD still answers.
# A write's `ContentType` holds only what a header value may be, so it is sent
# as it is too: the requests' `content_type` member, their `Content-Type`.
# =============================================================================

from objectstore.user_metadata import ContentType, UserMetadata


def s3_metadata_field(metadata: UserMetadata) -> Optional[Dict[String, String]]:
    """The `metadata` member of a PutObject or CreateMultipartUpload request:
    none for no entry, so a write with none sends what it sent before."""
    if metadata.is_empty():
        return None
    var out = Dict[String, String]()
    for i in range(len(metadata)):
        out[metadata.key_at(i)] = metadata.value_at(i)
    return Optional[Dict[String, String]](out^)


def s3_content_type_field(content_type: Optional[ContentType]) -> Optional[String]:
    """The `content_type` member of a PutObject or CreateMultipartUpload
    request: none for none, so a write that names none sends what it sent
    before."""
    if not content_type:
        return None
    return Optional[String](content_type.value().text())


def s3_user_metadata(answer: Optional[Dict[String, String]]) -> UserMetadata:
    """The user metadata of an answer's `metadata` map as it came, keys
    lower-cased; none for no map."""
    var out = UserMetadata()
    if not answer:
        return out^
    for e in answer.value().items():
        out.set_answered(e.key, e.value)
    return out^
