# =============================================================================
# hashing -- FNV-1a, the one spelling of its constants and its fold, the
# xxh3-64 scalar reference (seed 0 and seeded), the row sample's hash (sample
# version 1), and CRC-32C (Castagnoli).
# =============================================================================
#
# A leaf package with ZERO deps, so the observability packages, the name
# registry, the row format, the plan's row-sample expression and any other
# package that needs a cheap, stable, non-cryptographic hash of a byte string
# can share one definition without depending on each other. Import it flat:
#
#     from hashing import fnv1a_32, fnv1a_64, xxh3_64_scalar_span
#     var id = fnv1a_32(name.as_bytes())
#
# Neither FNV-1a nor xxh3 nor CRC-32C is a cryptographic hash or collision
# resistant against an adversary; use them for identifiers, table keys and
# checksums over trusted bytes only.
#
# `xxh3_64_seeded_span` is xxh3-64 with a 64-bit seed over up to 240 bytes;
# `row_sample_hash`, `row_sample_key`, `row_sample_in_range` and
# `row_sample_mix` are the hash of the row sample, whose bits are the format
# of sample version 1 (`row_sample.mojo`).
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
from .row_sample import (
    ROW_SAMPLE_KEY_FLIP,
    ROW_SAMPLE_VERSION,
    row_sample_hash,
    row_sample_in_range,
    row_sample_key,
    row_sample_mix,
)

from .xxh3 import (
    XXH3_MAX_KEY_LEN,
    xxh3_64_scalar_bytes,
    xxh3_64_scalar_span,
    xxh3_64_seeded_span,
)
