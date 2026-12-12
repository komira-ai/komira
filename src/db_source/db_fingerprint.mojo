# =============================================================================
# db_fingerprint — the identity of a database scan binding.
# =============================================================================
#
# A database binding's fingerprint is the FNV-1a hash of its kind name folded
# with every param, in sorted-key order: the location, the table or query and
# every bound value are in it, so two bindings that read different data have
# different fingerprints. It is a function of the data alone (no counter, no
# clock), so a second process builds the same number. The Python package
# computes the same number for the bindings it authors; the golden values in
# the tests of both languages pin it.
# =============================================================================

from scan_source.scan_params import ScanParams, param_hash_string


comptime _FNV64_OFFSET: UInt64 = 14695981039346656037


def db_binding_fingerprint(kind_name: String, params: ScanParams) -> UInt64:
    """The fingerprint (and structural id) of a binding of `kind_name` over
    `params`."""
    return params.hash_into(param_hash_string(kind_name, _FNV64_OFFSET))
