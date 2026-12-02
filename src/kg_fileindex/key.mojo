# =============================================================================
# key -- FileIndexKey, what a file index depends on, and the indexer set.
# =============================================================================
#
# A file index depends only on the bytes of the file and on what indexed it:
# the digest of the file's blob, the indexer's id and version, and the digest
# of the language configuration it ran with. Nothing else goes into the key, so
# an unchanged, renamed or reverted file finds the index it had, and a new
# indexer version (or configuration) misses it.
#
# The key's bytes are four protobuf fields, in field-number order and all
# present: 1 blob_digest (32 bytes), 2 indexer_id, 3 indexer_version,
# 4 language_config_digest (32 bytes). `FileIndexKey.digest` is the SHA-256 of
# them, the name a store files the index under. The same four fields open the
# header of the stored object (object.mojo).
#
# The indexer set digest names the set of indexers a repository's indexing ran
# with: `indexer_set_digest` sorts the (id, version) pairs by id and hashes one
# protobuf message per pair (1 id, 2 version), each as a field 1 of the
# whole, so the same set gives the same digest in any order.

from protobuf import pb_write_bytes_field, pb_write_message_field, pb_write_string_field

from .digest import Sha256Digest, file_index_malformed


def _check_name(value: String, what: String) raises:
    if value.byte_length() == 0:
        raise file_index_malformed("the " + what + " is empty")


struct FileIndexKey(Copyable, Movable):
    """What a file index depends on.

    Fields:
        blob_digest: The SHA-256 of the file's bytes.
        indexer_id: The indexer's id.
        indexer_version: The indexer's version.
        language_config_digest: The SHA-256 of the language configuration the
            indexer ran with.
    """

    var blob_digest: Sha256Digest
    var indexer_id: String
    var indexer_version: String
    var language_config_digest: Sha256Digest

    def __init__(
        out self,
        var blob_digest: Sha256Digest,
        var indexer_id: String,
        var indexer_version: String,
        var language_config_digest: Sha256Digest,
    ) raises:
        """The key of a file index.

        Raises:
            An Error beginning `FILE_INDEX_MALFORMED` when the indexer id or
            version is empty.
        """
        _check_name(indexer_id, "indexer id")
        _check_name(indexer_version, "indexer version")
        self.blob_digest = blob_digest^
        self.indexer_id = indexer_id^
        self.indexer_version = indexer_version^
        self.language_config_digest = language_config_digest^

    def encode(self) -> List[UInt8]:
        """The key's bytes (see the module header)."""
        var out = List[UInt8]()
        self.write_fields(out)
        return out^

    def write_fields(self, mut out: List[UInt8]):
        """Append the key's four fields to `out`."""
        var blob = self.blob_digest.bytes()
        var config = self.language_config_digest.bytes()
        pb_write_bytes_field(out, 1, Span(blob))
        pb_write_string_field(out, 2, self.indexer_id)
        pb_write_string_field(out, 3, self.indexer_version)
        pb_write_bytes_field(out, 4, Span(config))

    def digest(self) -> Sha256Digest:
        """The SHA-256 of the key's bytes: the name of the index in a store."""
        var bytes = self.encode()
        return Sha256Digest.of(Span(bytes))


@fieldwise_init
struct IndexerRef(Copyable, Movable):
    """One indexer of a set: its id and version.

    Fields:
        id: The indexer's id.
        version: The indexer's version.
    """

    var id: String
    var version: String


def indexer_set_digest(indexers: List[IndexerRef]) raises -> Sha256Digest:
    """The digest of a set of indexers, the same for the same set in any
    order (see the module header).

    Raises:
        An Error beginning `FILE_INDEX_MALFORMED` when the set is empty, an id
        or a version is empty, or two indexers have the same id.
    """
    if len(indexers) == 0:
        raise file_index_malformed("an indexer set is empty")
    var order = List[Int](capacity=len(indexers))
    for i in range(len(indexers)):
        _check_name(indexers[i].id, "indexer id")
        _check_name(indexers[i].version, "indexer version")
        var j = len(order)
        order.append(i)
        while j > 0 and indexers[order[j]].id < indexers[order[j - 1]].id:
            var held = order[j]
            order[j] = order[j - 1]
            order[j - 1] = held
            j -= 1
    var out = List[UInt8]()
    for k in range(len(order)):
        ref ix = indexers[order[k]]
        if k > 0 and ix.id == indexers[order[k - 1]].id:
            raise file_index_malformed("indexer `" + ix.id + "` is in the set twice")
        var one = List[UInt8]()
        pb_write_string_field(one, 1, ix.id)
        pb_write_string_field(one, 2, ix.version)
        pb_write_message_field(out, 1, one)
    return Sha256Digest.of(Span(out))
