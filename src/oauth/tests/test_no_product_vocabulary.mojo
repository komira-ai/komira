# =============================================================================
# test_no_product_vocabulary.mojo — oauth names no product concept and
# holds no early year-month (2024 or 2025 with any month, or 2026 with month
# 01 to 08; earlier years are not matched).
# =============================================================================
#
# The package is a generic OAuth client: which issuer it talks to and what a
# token means are the deployment's business, so no identifier, comment or
# docstring of this package may name one. The check reads every library
# source file (declared as test data in the BUCK file; the tests/ directory is
# not among them) and fails naming the file and line of each hit. So that an
# empty or partial staging cannot be a vacuous green, `__init__.mojo` and
# every `oauth.<module>` a staged file imports must be staged. The words
# and date spellings are komira_test_vocabulary's, with one word taken out:
# the OAuth term for what a client asks a token endpoint for (RFC 6749
# section 1.3, the `client_credentials` one and the `grant_type` parameter
# that names it) is this package's subject, not a product concept. The test
# checks that exactly that one word is taken out, so a word added to the
# shared list still applies here.
# =============================================================================

from std.os import listdir
from std.testing import assert_equal, assert_true

from komira_test_vocabulary import banned_words, scan_text


comptime ROOT = "src/oauth"
comptime _IMPORT = "from oauth."


def _oauth_term() -> String:
    # Built from parts, as komira_test_vocabulary builds its words.
    return String("gra") + "nt"


def _imported_modules(text: String) -> List[String]:
    """The `<module>` of each `from oauth.<module> import` in `text`."""
    var out = List[String]()
    var at = text.find(_IMPORT).or_else(-1)
    while at >= 0:
        var start = at + String(_IMPORT).byte_length()
        var b = text.as_bytes()
        var end = start
        while end < len(b) and b[end] != 0x20 and b[end] != 0x0A:
            end += 1
        out.append(String(text[byte = start:end]))
        at = text.find(_IMPORT, end).or_else(-1)
    return out^


def _staging_gaps(files: List[String], texts: List[String]) -> String:
    """A line per module that must be staged and is not: `__init__` and
    every `oauth.<module>` a staged file imports."""
    var need = List[String]()
    need.append(String("__init__"))
    for i in range(len(texts)):
        var mods = _imported_modules(texts[i])
        for k in range(len(mods)):
            need.append(mods[k].copy())
    var gaps = String("")
    for i in range(len(need)):
        var path = String(ROOT) + "/" + need[i] + ".mojo"
        var found = False
        for j in range(len(files)):
            if files[j] == path:
                found = True
        if not found:
            gaps += path + " is not staged\n"
    return gaps^


def test_staging_rule() raises:
    """The staging rule itself: a missing `__init__` and a module imported
    but not staged are each named; a complete staging names nothing."""
    var files = List[String]()
    files.append(String(ROOT) + "/__init__.mojo")
    files.append(String(ROOT) + "/a.mojo")
    var texts = List[String]()
    texts.append(String("from oauth.a import (\n    X,\n)\nfrom oauth.b import Y\n"))
    texts.append(String("# no import\n"))
    assert_equal(_staging_gaps(files, texts), String(ROOT) + "/b.mojo is not staged\n")
    files.append(String(ROOT) + "/b.mojo")
    assert_equal(_staging_gaps(files, texts), "")
    var no_init = List[String]()
    no_init.append(String(ROOT) + "/a.mojo")
    var empty = List[String]()
    assert_equal(_staging_gaps(no_init, empty), String(ROOT) + "/__init__.mojo is not staged\n")


def test_library_names_no_product_vocabulary() raises:
    var all_words = banned_words()
    var banned = List[String]()
    for i in range(len(all_words)):
        if all_words[i] != _oauth_term():
            banned.append(all_words[i])
    assert_equal(len(banned), len(all_words) - 1, "the one OAuth term is taken out")
    var files = List[String]()
    for name in listdir(ROOT):
        var n = String(name)
        if n.endswith(".mojo"):
            files.append(String(ROOT) + "/" + n)
    var texts = List[String]()
    for i in range(len(files)):
        with open(files[i], "r") as f:
            texts.append(f.read())
    assert_true(len(files) > 0, "library sources staged")
    assert_equal(_staging_gaps(files, texts), "", "library sources staged")
    var hits = List[String]()
    for i in range(len(files)):
        scan_text(files[i], texts[i], banned, hits)
    var report = String("")
    for i in range(len(hits)):
        report += hits[i] + "\n"
    assert_equal(
        report,
        String(""),
        "product vocabulary or an early date in oauth:\n" + report,
    )


def main() raises:
    test_staging_rule()
    test_library_names_no_product_vocabulary()
    print("PASS oauth test_no_product_vocabulary")
