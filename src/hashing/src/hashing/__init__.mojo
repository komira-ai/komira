# =============================================================================
# hashing -- FNV-1a, the one spelling of its constants and its fold, and the
# xxh3-64 scalar reference.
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
# Neither FNV-1a nor xxh3 is a cryptographic hash or collision resistant
# against an adversary; use them for identifiers and table keys over trusted
# names only.
# =============================================================================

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
