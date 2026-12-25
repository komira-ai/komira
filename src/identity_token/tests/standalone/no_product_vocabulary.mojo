# =============================================================================
# test_no_product_vocabulary.mojo: identity_token names no product concept
#   and holds no early year-month (2024 or 2025 with any month, or 2026 with
#   month 01 to 08; earlier years are not matched).
# =============================================================================
#
# The token names an organization as `org` and a principal as a UUID; what
# those mean is the issuer's business, so no identifier, comment or
# docstring of this package may name a product concept. The check reads
# every library source file (declared as test data in the BUCK file; the
# tests/ directory is not among them) and fails naming the file and line of
# each hit. The words and date spellings are komira_test_vocabulary's.
# =============================================================================

from std.testing import assert_equal

from komira_test_vocabulary import scan_library


def test_library_names_no_product_vocabulary() raises:
    # All four library files, so a partial staging cannot be a vacuous
    # green.
    var report = scan_library(String("src/identity_token"), 4)
    assert_equal(
        report,
        String(""),
        "product vocabulary or an early date in identity_token:\n" + report,
    )


def main() raises:
    test_library_names_no_product_vocabulary()
    print("PASS identity_token test_no_product_vocabulary")
