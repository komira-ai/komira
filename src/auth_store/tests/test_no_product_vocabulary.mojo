# =============================================================================
# test_no_product_vocabulary.mojo -- the auth store's sources name no product
# concept and hold no early year-month (komira_test_vocabulary says which
# words and date spellings).
# =============================================================================
#
# The check reads every library source file (declared as test data in the
# BUCK file; tests/ is not among them) and fails naming the file and line of
# each hit.
# =============================================================================

from std.testing import assert_equal

from komira_test_vocabulary import scan_library


def test_library_names_no_product_vocabulary() raises:
    # All seven library files, so an empty staging cannot be a vacuous green.
    var report = scan_library(String("src/auth_store"), 7)
    assert_equal(
        report,
        String(""),
        "product vocabulary or an early date in the auth store:\n" + report,
    )


def main() raises:
    test_library_names_no_product_vocabulary()
    print("PASS auth_store test_no_product_vocabulary")
