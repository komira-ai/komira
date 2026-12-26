# =============================================================================
# db/tests/test_proto_json.mojo
# The proto3-canonical-JSON serde for nested columns (proto_json.mojo): string
# escaping, the three map shapes written in sorted key order and read back, a
# nested message and a repeated message, and the refusals of the decoders.
# =============================================================================
# Every expected text is written out by hand from the proto3 JSON mapping,
# never computed by the code under test.
# =============================================================================

from std.collections.dict import Dict
from std.testing import assert_equal, assert_true

from json import JsonValue
from db.proto_json import (
    ProtoJsonable,
    from_proto_json,
    json_escape,
    message_from_proto_json,
    repeated_from_proto_json,
    to_proto_json,
)


struct _Item(ProtoJsonable):
    var name: String

    def __init__(out self, var name: String):
        self.name = name^

    def to_json_object(self) -> String:
        return String('{"name":') + json_escape(self.name) + String("}")

    @staticmethod
    def from_json_value(v: JsonValue) raises -> _Item:
        if not v.is_object():
            raise Error("_Item: not an object")
        return _Item(v.get("name").as_string())


def _decode_err[T: Copyable & Deinitable](s: String) -> String:
    try:
        _ = from_proto_json[T](s)
    except e:
        return String(e)
    return String("no error")


def test_json_escape_quotes_and_names_each_control_byte() raises:
    assert_equal(json_escape(""), '""')
    assert_equal(json_escape("plain"), '"plain"')
    assert_equal(json_escape('a"b'), '"a\\"b"')
    assert_equal(json_escape("a\\b"), '"a\\\\b"')
    assert_equal(json_escape("l1\nl2"), '"l1\\nl2"')
    assert_equal(json_escape("a\rb"), '"a\\rb"')
    assert_equal(json_escape("a\tb"), '"a\\tb"')
    # Other control bytes are written as \u00XX with lowercase hex digits.
    assert_equal(json_escape("\x01"), '"\\u0001"')
    assert_equal(json_escape("\x1f"), '"\\u001f"')
    assert_equal(json_escape("\x0b"), '"\\u000b"')
    # 0x20 is the first byte written as itself.
    assert_equal(json_escape(" "), '" "')


def test_string_map_is_written_in_sorted_key_order() raises:
    var d = Dict[String, String]()
    d["b"] = "2"
    d["a"] = 'q"'
    d["c"] = ""
    assert_equal(to_proto_json(d), '{"a":"q\\"","b":"2","c":""}')
    assert_equal(to_proto_json(Dict[String, String]()), "{}")


def test_int64_map_values_are_json_strings() raises:
    var d = Dict[String, Int64]()
    d["z"] = Int64(-5)
    d["k"] = Int64(9223372036854775807)
    assert_equal(to_proto_json(d), '{"k":"9223372036854775807","z":"-5"}')
    assert_equal(to_proto_json(Dict[String, Int64]()), "{}")


def test_int32_map_keys_are_decimal_strings_in_numeric_order() raises:
    var d = Dict[Int32, String]()
    d[Int32(10)] = "ten"
    d[Int32(-3)] = "minus"
    d[Int32(2)] = "two"
    assert_equal(
        to_proto_json(d), '{"-3":"minus","2":"two","10":"ten"}'
    )


def test_string_map_decodes_and_ignores_a_non_object() raises:
    var d = from_proto_json[Dict[String, String]]('{"a":"1","b":"x y"}')
    assert_equal(len(d), 2)
    assert_equal(d["a"], "1")
    assert_equal(d["b"], "x y")
    assert_equal(len(from_proto_json[Dict[String, String]]("[1,2]")), 0)
    assert_equal(
        _decode_err[Dict[String, String]]('{"a":1}'),
        "JsonError: as_string() on a non-string value",
    )


def test_int64_map_decodes_strings_and_numbers() raises:
    var d = from_proto_json[Dict[String, Int64]]('{"a":"-7","b":8}')
    assert_equal(len(d), 2)
    assert_equal(d["a"], Int64(-7))
    assert_equal(d["b"], Int64(8))
    assert_equal(len(from_proto_json[Dict[String, Int64]]("null")), 0)
    assert_equal(
        _decode_err[Dict[String, Int64]]('{"a":true}'),
        "JsonError: as_int64() on a non-numeric value",
    )


def test_int32_map_decodes_signed_decimal_keys() raises:
    var d = from_proto_json[Dict[Int32, String]]('{"-3":"m","0":"z","42":"x"}')
    assert_equal(len(d), 3)
    assert_equal(d[Int32(-3)], "m")
    assert_equal(d[Int32(0)], "z")
    assert_equal(d[Int32(42)], "x")
    assert_equal(len(from_proto_json[Dict[Int32, String]]("5")), 0)


def test_int32_map_refuses_a_bad_key() raises:
    assert_equal(
        _decode_err[Dict[Int32, String]]('{"":"x"}'),
        "proto_json: empty integer key",
    )
    assert_equal(
        _decode_err[Dict[Int32, String]]('{"1a":"x"}'),
        "proto_json: non-numeric integer key byte",
    )
    assert_equal(
        _decode_err[Dict[Int32, String]]('{"/":"x"}'),
        "proto_json: non-numeric integer key byte",
    )
    assert_equal(
        _decode_err[Dict[Int32, String]]('{":":"x"}'),
        "proto_json: non-numeric integer key byte",
    )


def test_a_type_without_a_map_codec_is_refused() raises:
    assert_equal(
        _decode_err[List[String]]("{}"),
        "db.from_proto_json[T]: no map codec for this type — for a nested"
        " ProtoJsonable struct use message_from_proto_json /"
        " repeated_from_proto_json instead",
    )


def test_a_nested_message_round_trips() raises:
    var item = _Item('a"b')
    var text = to_proto_json(item)
    assert_equal(text, '{"name":"a\\"b"}')
    var back = message_from_proto_json[_Item](text)
    assert_equal(back.name, 'a"b')


def test_a_repeated_message_round_trips() raises:
    var items = List[_Item]()
    items.append(_Item("one"))
    items.append(_Item("two"))
    var text = to_proto_json(items)
    assert_equal(text, '[{"name":"one"},{"name":"two"}]')
    var back = repeated_from_proto_json[_Item](text)
    assert_equal(len(back), 2)
    assert_equal(back[0].name, "one")
    assert_equal(back[1].name, "two")
    assert_equal(to_proto_json(List[_Item]()), "[]")
    assert_equal(len(repeated_from_proto_json[_Item]("[]")), 0)
    assert_equal(len(repeated_from_proto_json[_Item]("{}")), 0)


def test_message_decoders_pass_the_struct_refusal_through() raises:
    var msg = String("no error")
    try:
        _ = message_from_proto_json[_Item]("[1]")
    except e:
        msg = String(e)
    assert_equal(msg, "_Item: not an object")
    msg = String("no error")
    try:
        _ = repeated_from_proto_json[_Item]("[3]")
    except e:
        msg = String(e)
    assert_equal(msg, "_Item: not an object")


def main() raises:
    print("== db proto_json ==")
    test_json_escape_quotes_and_names_each_control_byte()
    test_string_map_is_written_in_sorted_key_order()
    test_int64_map_values_are_json_strings()
    test_int32_map_keys_are_decimal_strings_in_numeric_order()
    test_string_map_decodes_and_ignores_a_non_object()
    test_int64_map_decodes_strings_and_numbers()
    test_int32_map_decodes_signed_decimal_keys()
    test_int32_map_refuses_a_bad_key()
    test_a_type_without_a_map_codec_is_refused()
    test_a_nested_message_round_trips()
    test_a_repeated_message_round_trips()
    test_message_decoders_pass_the_struct_refusal_through()
    print("PASS test_proto_json")
