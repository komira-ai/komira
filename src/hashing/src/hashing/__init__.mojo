# =============================================================================
# hashing -- FNV-1a, the one spelling of its constants and its fold, the
# xxh3-64 scalar reference, and CRC-32C (Castagnoli).
# =============================================================================
#
# A leaf package with ZERO deps, so the observability packages, the name
# registry, the row format and any other package that needs a cheap, stable,
# non-cryptographic hash of a byte string can share one definition without
# depending on each other. Import it flat:
#
#     from hashing import fnv1a_32, fnv1a_64, xxh3_64_scalar_span
#     var id = fnv1a_32(name.as_bytes())
#
# Neither FNV-1a nor xxh3 nor CRC-32C is a cryptographic hash or collision
# resistant against an adversary; use them for identifiers, table keys and
# checksums over trusted bytes only.
#
# `crc32c` is the checksum that checksummed formats store; `crc32c_append`
# carries a finished CRC over more bytes:
#
#     from hashing import crc32c, crc32c_append
#     var crc = crc32c_append(crc32c(head), tail)
# =============================================================================

from .crc32c import crc32c, crc32c_append

from .fnv1a import (
    FNV1A_32_OFFSET_BASIS,
    FNV1A_32_PRIME,
    FNV1A_64_OFFSET_BASIS,
    FNV1A_64_PRIME,
    fnv1a_32,
    fnv1a_64,
)
from .xxh3 import (
    XXH3_MAX_KEY_LEN,
    xxh3_64_scalar_bytes,
    xxh3_64_scalar_span,
)
