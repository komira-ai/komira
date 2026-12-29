# The fingerprint of a database binding: the two golden values that the Python
# package also asserts, that every param is in it, and that the order params
# were put in does not matter.

from std.testing import TestSuite, assert_equal, assert_not_equal

from db_source import db_arg_key, db_binding_fingerprint
from scan_source.scan_params import ParamValue, ScanParams


comptime _TABLE_KIND = "komira.sqlite.table"
comptime _QUERY_KIND = "komira.sqlite.query"
comptime _QUERY_TEXT = "SELECT id FROM orders WHERE cents > ? AND paid = ?"


def _table_params(path: String, table: String) -> ScanParams:
    var p = ScanParams()
    p.put_str("path", String(path))
    p.put_str("table", String(table))
    return p^


def _query_params() -> ScanParams:
    var p = ScanParams()
    p.put_str("path", "/data/shop.db")
    p.put_str("query", _QUERY_TEXT)
    p.put_i64(db_arg_key(0), Int64(1000))
    p.put_bool(db_arg_key(1), True)
    p.put_f64(db_arg_key(2), 2.5)
    p.put(db_arg_key(3), ParamValue.of_bytes("00ff"))
    p.put_str(db_arg_key(4), "2026-12-01")
    return p^


def test_table_golden() raises:
    assert_equal(
        db_binding_fingerprint(
            _TABLE_KIND, _table_params("/data/shop.db", "orders")
        ),
        UInt64(10332199026015634786),
    )


def test_query_golden_with_every_arg_type() raises:
    assert_equal(
        db_binding_fingerprint(_QUERY_KIND, _query_params()),
        UInt64(4212582437346799324),
    )


def test_every_param_is_in_the_fingerprint() raises:
    var base = db_binding_fingerprint(
        _TABLE_KIND, _table_params("/data/shop.db", "orders")
    )
    assert_not_equal(
        base,
        db_binding_fingerprint(
            _TABLE_KIND, _table_params("/data/other.db", "orders")
        ),
    )
    assert_not_equal(
        base,
        db_binding_fingerprint(
            _TABLE_KIND, _table_params("/data/shop.db", "items")
        ),
    )
    assert_not_equal(
        base,
        db_binding_fingerprint(
            _QUERY_KIND, _table_params("/data/shop.db", "orders")
        ),
    )
    var changed_value = _query_params()
    changed_value.put_i64(db_arg_key(0), Int64(1001))
    assert_not_equal(
        db_binding_fingerprint(_QUERY_KIND, _query_params()),
        db_binding_fingerprint(_QUERY_KIND, changed_value),
    )
    var changed_tag = _query_params()
    changed_tag.put_str(db_arg_key(3), "00ff")
    assert_not_equal(
        db_binding_fingerprint(_QUERY_KIND, _query_params()),
        db_binding_fingerprint(_QUERY_KIND, changed_tag),
    )
    var extra_arg = _query_params()
    extra_arg.put_i64(db_arg_key(5), Int64(0))
    assert_not_equal(
        db_binding_fingerprint(_QUERY_KIND, _query_params()),
        db_binding_fingerprint(_QUERY_KIND, extra_arg),
    )


def test_the_order_params_were_put_in_does_not_matter() raises:
    var reversed = ScanParams()
    reversed.put_str("table", "orders")
    reversed.put_str("path", "/data/shop.db")
    assert_equal(
        db_binding_fingerprint(_TABLE_KIND, reversed),
        UInt64(10332199026015634786),
    )


def main() raises:
    TestSuite.discover_tests[__functions_in_module()]().run()
