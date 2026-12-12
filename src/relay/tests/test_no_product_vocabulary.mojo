# =============================================================================
# test_no_product_vocabulary.mojo: the relay's sources name no product concept
# and hold no early date (komira_test_vocabulary says which words and date
# spellings).
#
# The relay routes opaque frames by share id, so no identifier, comment or
# docstring of this package may name a product concept. The check reads every
# library source file (declared as test data in the BUCK file; the tests/
# directory is not among them) and fails naming the file and line of each hit.
# The words and date spellings are komira_test_vocabulary's.
# =============================================================================

from std.testing import assert_equal

from komira_test_vocabulary import scan_library


def test_library_names_no_product_vocabulary() raises:
    # All eight library files (the frame codec is websocket's), so a partial
    # staging cannot be a vacuous green.
    var report = scan_library(String("src/relay"), 8)
    assert_equal(
        report,
        String(""),
        "product vocabulary or an early date in relay:\n" + report,
    )


def main() raises:
    test_library_names_no_product_vocabulary()
    print("PASS relay test_no_product_vocabulary")
