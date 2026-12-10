# =============================================================================
# unicode_norm/normalize.mojo -- NFKC, Unicode Normalization Form KC.
# =============================================================================
#
# Not written yet: `nfkc` returns its text unchanged, so the tests that hold
# NFKC fail until the tables and the algorithm land.
# =============================================================================


def nfkc(text: StringSlice) -> String:
    """The NFKC form of `text` (Unicode 18.0.0), as UTF-8."""
    return String(text)
