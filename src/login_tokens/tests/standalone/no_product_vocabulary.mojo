# =============================================================================
# test_no_product_vocabulary.mojo — login_tokens names no product concept and
# holds no early year-month (2024 or 2025 with any month, or 2026 with month 01
# to 08; earlier years are not matched).
# =============================================================================
#
# The package is a generic token library: what a session, a key or an invite
# grants is the deployment's business, so no identifier, comment or docstring of
# it may name a product concept. The check reads every library source file
# (declared as test data in the BUCK file; the tests/ directory is not among
# them) with komira_test_vocabulary's word list and date rule, and fails naming
# the file and line of each hit.
# =============================================================================

from std.testing import assert_equal

from komira_test_vocabulary import scan_library


def test_library_names_no_product_vocabulary() raises:
    # All four library files, so a partial staging cannot be a vacuous green.
    var report = scan_library(String("src/login_tokens"), 4)
    assert_equal(
        report,
        String(""),
        "product vocabulary or an early date in login_tokens:\n" + report,
    )


def main() raises:
    test_library_names_no_product_vocabulary()
    print("PASS login_tokens test_no_product_vocabulary")
