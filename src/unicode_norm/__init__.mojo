# =============================================================================
# unicode_norm — Unicode normalisation: NFKC.
# =============================================================================
#
#   * `nfkc(text)`: the NFKC form of `text` (UAX #15), byte for byte what the
#     Rust crate unicode-normalization 0.1.26 gives, over its Unicode 18.0.0
#     tables (normalize.mojo). Two texts that are the same characters typed
#     different ways have one NFKC form: a password is normalised with it
#     before it is hashed, compared or measured.
#
# The package is pure: it reads no file, opens no connection and reads no
# clock. The tables are compiled in (ccc_data.mojo, composition_data.mojo,
# decomposition_index.mojo, decomposition_chars.mojo).
#
# Deps: none.
# =============================================================================

from unicode_norm.normalize import (
    nfkc,
)
