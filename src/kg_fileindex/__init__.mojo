# =============================================================================
# kg_fileindex -- the stored index of one file, keyed by what it depends on.
# =============================================================================
#
#   key         FileIndexKey (blob digest, indexer id, indexer version,
#               language config digest) and its digest; IndexerRef and
#               indexer_set_digest.
#   object      FileIndexObject: the header (the key and the indexer set
#               digest), then one SCIP Document; encode and decode.
#   canonical   canonicalize_document: one order for a document's
#               occurrences, symbols and relationships.
#   digest      Sha256Digest, and the FILE_INDEX_MALFORMED token.
# =============================================================================

from .canonical import canonicalize_document
from .digest import FILE_INDEX_MALFORMED, Sha256Digest
from .key import FileIndexKey, IndexerRef, indexer_set_digest
from .object import FILE_INDEX_FORMAT_VERSION, FileIndexObject
