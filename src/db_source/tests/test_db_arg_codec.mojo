# The `arg.<i>` keys and the hex of a bytes value: the key of each index, the
# values read back in index order whatever order the map sorts them in, every
# refusal of a malformed or gapped key, and the hex codec in both directions.
# Each refusal is asserted by its full message.

from std.testing import TestSuite, assert_equal

from db_source import (
    db_arg_index,
    db_arg_key,
    db_args_from_params,
    db_hex_decode,
    db_hex_encode,
)
from scan_source.scan_params import (
    PARAM_BOOL,
    PARAM_BYTES,
    PARAM_F64,
    PARAM_I64,
    PARAM_STR,
    ParamValue,
    ScanParams,
)


def _args_error(params: ScanParams) -> String:
    try:
        _ = db_args_from_params(params)
    except e:
        return String(e)
    return String("<no error>")


def _index_error(key: String) -> String:
    try:
        _ = db_arg_index(key)
    except e:
        return String(e)
    return String("<no error>")


def _hex_error(text: String) -> String:
    try:
        _ = db_hex_decode(text)
    except e:
        return String(e)
    return String("<no error>")


def test_arg_key_is_the_prefix_and_the_decimal_index() raises:
    assert_equal(db_arg_key(0), "arg.0")
    assert_equal(db_arg_key(9), "arg.9")
    assert_equal(db_arg_key(10), "arg.10")
    assert_equal(db_arg_key(123456789), "arg.123456789")


def test_arg_index_reads_a_key_back_and_ignores_other_keys() raises:
    assert_equal(db_arg_index("arg.0"), 0)
    assert_equal(db_arg_index("arg.7"), 7)
    assert_equal(db_arg_index("arg.10"), 10)
    assert_equal(db_arg_index("arg.123456789"), 123456789)
    assert_equal(db_arg_index("path"), -1)
    assert_equal(db_arg_index("argument"), -1)
    assert_equal(db_arg_index("arg"), -1)
    assert_equal(db_arg_index("xarg.1"), -1)


def test_arg_index_refuses_a_malformed_key() raises:
    assert_equal(
        _index_error("arg."),
        "DATABASE_LOCATION_REFUSED: decode params: the key 'arg.' has no"
        " index after 'arg.'",
    )
    assert_equal(
        _index_error("arg.01"),
        "DATABASE_LOCATION_REFUSED: decode params: the key 'arg.01' has a"
        " leading zero in its index",
    )
    assert_equal(
        _index_error("arg.00"),
        "DATABASE_LOCATION_REFUSED: decode params: the key 'arg.00' has a"
        " leading zero in its index",
    )
    assert_equal(
        _index_error("arg.x"),
        "DATABASE_LOCATION_REFUSED: decode params: the key 'arg.x' is not"
        " 'arg.' followed by a decimal number",
    )
    assert_equal(
        _index_error("arg.-1"),
        "DATABASE_LOCATION_REFUSED: decode params: the key 'arg.-1' is not"
        " 'arg.' followed by a decimal number",
    )
    assert_equal(
        _index_error("arg.1x"),
        "DATABASE_LOCATION_REFUSED: decode params: the key 'arg.1x' is not"
        " 'arg.' followed by a decimal number",
    )
    assert_equal(
        _index_error("arg.1234567890"),
        "DATABASE_LOCATION_REFUSED: decode params: the key 'arg.1234567890'"
        " has an index of more than 9 digits",
    )


def test_args_come_back_in_index_order_not_key_order() raises:
    """Twelve values: as text `arg.10` and `arg.11` sort before `arg.2`."""
    var params = ScanParams()
    params.put_str("path", "/data/shop.db")
    for i in range(12):
        params.put_i64(db_arg_key(i), Int64(100 + i))
    var args = db_args_from_params(params)
    assert_equal(len(args), 12)
    for i in range(12):
        assert_equal(args[i].tag, PARAM_I64)
        assert_equal(args[i].as_i64(), Int64(100 + i))


def test_args_keep_their_tags_and_values() raises:
    var params = ScanParams()
    params.put_i64(db_arg_key(0), Int64(-7))
    params.put_f64(db_arg_key(1), 2.5)
    params.put_bool(db_arg_key(2), True)
    params.put(db_arg_key(3), ParamValue.of_bytes("00ff"))
    params.put_str(db_arg_key(4), "2026-12-01")
    var args = db_args_from_params(params)
    assert_equal(len(args), 5)
    assert_equal(args[0].tag, PARAM_I64)
    assert_equal(args[0].as_i64(), Int64(-7))
    assert_equal(args[1].tag, PARAM_F64)
    assert_equal(args[1].as_f64(), 2.5)
    assert_equal(args[2].tag, PARAM_BOOL)
    assert_equal(args[2].as_bool(), True)
    assert_equal(args[3].tag, PARAM_BYTES)
    assert_equal(args[3].as_str(), "00ff")
    assert_equal(args[4].tag, PARAM_STR)
    assert_equal(args[4].as_str(), "2026-12-01")


def test_no_args_is_an_empty_list() raises:
    var params = ScanParams()
    params.put_str("path", "/data/shop.db")
    params.put_str("query", "SELECT 1")
    assert_equal(len(db_args_from_params(params)), 0)


def test_a_gap_in_the_indexes_is_refused_naming_the_missing_key() raises:
    var params = ScanParams()
    params.put_i64(db_arg_key(0), Int64(1))
    params.put_i64(db_arg_key(2), Int64(3))
    assert_equal(
        _args_error(params),
        "DATABASE_LOCATION_REFUSED: decode params: the key 'arg.1' is"
        " missing: argument keys run from 'arg.0' without a gap",
    )
    var starts_at_one = ScanParams()
    starts_at_one.put_i64(db_arg_key(1), Int64(1))
    assert_equal(
        _args_error(starts_at_one),
        "DATABASE_LOCATION_REFUSED: decode params: the key 'arg.0' is"
        " missing: argument keys run from 'arg.0' without a gap",
    )


def test_a_malformed_arg_key_is_refused_by_the_list_reader() raises:
    var params = ScanParams()
    params.put_i64("arg.0", Int64(1))
    params.put_i64("arg.01", Int64(2))
    assert_equal(
        _args_error(params),
        "DATABASE_LOCATION_REFUSED: decode params: the key 'arg.01' has a"
        " leading zero in its index",
    )


def test_hex_encodes_lowercase_two_digits_a_byte() raises:
    var bytes: List[UInt8] = [0, 255, 16, 171, 9, 10]
    assert_equal(db_hex_encode(bytes), "00ff10ab090a")
    assert_equal(db_hex_encode(List[UInt8]()), "")


def test_hex_decodes_what_it_encodes() raises:
    var every = List[UInt8]()
    for i in range(256):
        every.append(UInt8(i))
    var back = db_hex_decode(db_hex_encode(every))
    assert_equal(len(back), 256)
    for i in range(256):
        assert_equal(back[i], UInt8(i))
    assert_equal(len(db_hex_decode("")), 0)
    var two = db_hex_decode("00ff")
    assert_equal(len(two), 2)
    assert_equal(two[0], UInt8(0))
    assert_equal(two[1], UInt8(255))


def test_hex_refuses_an_odd_length_and_a_bad_digit() raises:
    assert_equal(
        _hex_error("abc"),
        "DATABASE_LOCATION_REFUSED: decode bytes: the hex text has an odd"
        " length of 3",
    )
    assert_equal(
        _hex_error("0g"),
        "DATABASE_LOCATION_REFUSED: decode bytes: the character at position 1"
        " is not a lowercase hex digit",
    )
    assert_equal(
        _hex_error("zz00"),
        "DATABASE_LOCATION_REFUSED: decode bytes: the character at position 0"
        " is not a lowercase hex digit",
    )
    assert_equal(
        _hex_error("00FF"),
        "DATABASE_LOCATION_REFUSED: decode bytes: the character at position 2"
        " is not a lowercase hex digit",
    )
    assert_equal(
        _hex_error("0 "),
        "DATABASE_LOCATION_REFUSED: decode bytes: the character at position 1"
        " is not a lowercase hex digit",
    )


def main() raises:
    TestSuite.discover_tests[__functions_in_module()]().run()
