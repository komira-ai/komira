# `check_sqlite_path`: an empty path and a `file:` path are refused by their
# full messages; a plain path, a relative one and one with a `:` inside are
# not.

from std.testing import TestSuite, assert_equal

from db_source import check_sqlite_path


def _error(path: String) -> String:
    try:
        check_sqlite_path(path)
    except e:
        return String(e)
    return String("<no error>")


def test_an_empty_path_is_refused() raises:
    assert_equal(
        _error(""),
        "DATABASE_LOCATION_REFUSED: open sqlite:: the path is empty",
    )


def test_a_file_uri_is_refused_with_its_text() raises:
    assert_equal(
        _error("file:shop.db?mode=rwc"),
        "DATABASE_LOCATION_REFUSED: open sqlite:file:shop.db?mode=rwc: a path"
        " that starts with 'file:' is a SQLite URI, which komira does not"
        " read",
    )
    assert_equal(
        _error("file:"),
        "DATABASE_LOCATION_REFUSED: open sqlite:file:: a path that starts"
        " with 'file:' is a SQLite URI, which komira does not read",
    )


def test_other_paths_are_accepted() raises:
    assert_equal(_error("/data/shop.db"), "<no error>")
    assert_equal(_error("shop.db"), "<no error>")
    assert_equal(_error("./file:shop.db"), "<no error>")
    assert_equal(_error("File:shop.db"), "<no error>")
    assert_equal(_error("a:b.db"), "<no error>")


def main() raises:
    TestSuite.discover_tests[__functions_in_module()]().run()
