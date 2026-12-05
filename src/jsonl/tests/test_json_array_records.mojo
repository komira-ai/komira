# =============================================================================
# test_json_array_records.mojo -- a JSON file that is one array of objects, as
# JSON Lines
# =============================================================================
#
#   * test_text_is_array -- `json_text_is_array` is true when the first byte
#     after optional JSON whitespace (and an optional UTF-8 byte order mark)
#     is `[`, false for `{`, a scalar, an empty text and a whitespace-only
#     text.
#   * test_flat_records_become_lines -- `[{...},{...}]` gives each record on
#     its own line, in order, each line ending in LF, with the record's
#     bytes unchanged.
#   * test_pretty_printed_records_become_one_line_each -- a record spread
#     over several lines (and CRLF) comes out on one line, its line breaks
#     written as spaces.
#   * test_empty_array_has_no_lines -- `[]` (and `[ ]`) gives no bytes.
#   * test_strings_with_brackets_and_quotes -- `]`, `}`, `{`, `[` and an
#     escaped quote inside a string, and arrays and objects nested in a
#     record, do not end the record early.
#   * test_byte_order_mark_and_whitespace -- a leading BOM and whitespace
#     around the array are skipped.
#   * test_refusals_name_the_problem -- every refusal with its exact message:
#     not an array, an empty file, an array of arrays, a scalar element, a
#     missing element, a missing comma, an array or element the file ends
#     inside of, a raw line break inside a string, content after the `]`.
# =============================================================================

from std.testing import assert_equal, assert_false, assert_true

from jsonl.array_records import json_array_to_lines, json_text_is_array


def _b(s: String) -> List[UInt8]:
    var out = List[UInt8]()
    out.extend(Span(s.as_bytes()))
    return out^


def _lines(text: String) raises -> String:
    var lines = json_array_to_lines(Span(_b(text)))
    return String(unsafe_from_utf8=Span(lines))


def _refusal(text: String) raises -> String:
    var msg = String("not refused: ") + text
    try:
        _ = json_array_to_lines(Span(_b(text)))
    except e:
        msg = String(e)
    return msg


def test_text_is_array() raises:
    assert_true(json_text_is_array(Span(_b('[{"a":1}]'))))
    assert_true(json_text_is_array(Span(_b(' \t\r\n[{"a":1}]'))))
    assert_true(json_text_is_array(Span(_b("[]"))))
    assert_false(json_text_is_array(Span(_b('{"a":1}\n{"a":2}\n'))))
    assert_false(json_text_is_array(Span(_b("  \n"))))
    assert_false(json_text_is_array(Span(_b(""))))
    assert_false(json_text_is_array(Span(_b("1"))))
    assert_false(json_text_is_array(Span(_b('"["'))))
    var bom = List[UInt8]()
    bom.append(0xEF)
    bom.append(0xBB)
    bom.append(0xBF)
    bom.extend(Span(_b("  [1]")))
    assert_true(json_text_is_array(Span(bom)))
    var only_bom = List[UInt8]()
    only_bom.append(0xEF)
    only_bom.append(0xBB)
    only_bom.append(0xBF)
    assert_false(json_text_is_array(Span(only_bom)))


def test_flat_records_become_lines() raises:
    assert_equal(
        _lines('[{"a":1,"b":"x"},{"a":2,"b":"y"},{"a":3}]'),
        '{"a":1,"b":"x"}\n{"a":2,"b":"y"}\n{"a":3}\n',
    )
    assert_equal(_lines('[{"a":1}]'), '{"a":1}\n')
    assert_equal(_lines('[ {"a":1} , {"a":2} ]\n'), '{"a":1}\n{"a":2}\n')
    assert_equal(_lines("[{}]"), "{}\n")


def test_pretty_printed_records_become_one_line_each() raises:
    var pretty = String('[\n  {\n    "a": 1,\n    "b": "x"\n  },\n')
    pretty += '  {"a": 2}\n]\n'
    assert_equal(
        _lines(pretty), '{     "a": 1,     "b": "x"   }\n{"a": 2}\n'
    )
    assert_equal(_lines('[\r\n{\r\n"a":1\r\n}\r\n]\r\n'), '{  "a":1  }\n')


def test_empty_array_has_no_lines() raises:
    assert_equal(len(json_array_to_lines(Span(_b("[]")))), 0)
    assert_equal(len(json_array_to_lines(Span(_b(" [ \n ] \n")))), 0)


def test_strings_with_brackets_and_quotes() raises:
    var rec = String('{"a":"]}\\"{[","b":[1,{"c":[2]}],"d":{"e":"\\\\"}}')
    assert_equal(_lines("[" + rec + ',{"a":"x"}]'), rec + '\n{"a":"x"}\n')


def test_byte_order_mark_and_whitespace() raises:
    var bytes = List[UInt8]()
    bytes.append(0xEF)
    bytes.append(0xBB)
    bytes.append(0xBF)
    bytes.extend(Span(_b('\n [{"a":1}] \n')))
    var lines = json_array_to_lines(Span(bytes))
    assert_equal(String(unsafe_from_utf8=Span(lines)), '{"a":1}\n')


def test_refusals_name_the_problem() raises:
    var p = String("json array: ")
    assert_equal(
        _refusal('{"a":1}\n{"a":2}\n'),
        p + "the file is not one JSON array: it starts with '{'",
    )
    assert_equal(
        _refusal("1"), p + "the file is not one JSON array: it starts with '1'"
    )
    var empty = p + "the file is empty; a JSON array starts with '['"
    assert_equal(_refusal(""), empty)
    assert_equal(_refusal(" \n\t"), empty)
    var not_object = ", not an object; each element of the array must be one"
    not_object += " JSON object (a record)"
    assert_equal(
        _refusal("[[1,2],[3]]"), p + "element 1 is an array" + not_object
    )
    assert_equal(
        _refusal('[{"a":1},[2]]'), p + "element 2 is an array" + not_object
    )
    assert_equal(_refusal("[1]"), p + "element 1 is a number" + not_object)
    assert_equal(_refusal('["x"]'), p + "element 1 is a string" + not_object)
    assert_equal(_refusal("[null]"), p + "element 1 is null" + not_object)
    assert_equal(_refusal("[true]"), p + "element 1 is a boolean" + not_object)
    assert_equal(
        _refusal("[x]"),
        p
        + "element 1 is not a JSON value: it starts with 'x'"
        + not_object,
    )
    assert_equal(
        _refusal('[{"a":1},]'),
        p + "element 2 is missing: found ']' where an object should be",
    )
    assert_equal(
        _refusal("[,]"),
        p + "element 1 is missing: found ',' where an object should be",
    )
    assert_equal(
        _refusal('[{"a":1},,{"a":2}]'),
        p + "element 2 is missing: found ',' where an object should be",
    )
    assert_equal(
        _refusal('[{"a":1}{"a":2}]'),
        p + "expected ',' or ']' after element 1, found '{'",
    )
    assert_equal(
        _refusal("["), p + "the array is not closed: the file ends before element 1"
    )
    assert_equal(
        _refusal('[{"a":1},'),
        p + "the array is not closed: the file ends before element 2",
    )
    assert_equal(
        _refusal('[{"a":1}'),
        p + "the array is not closed: the file ends after element 1 with no ']'",
    )
    assert_equal(
        _refusal('[{"a":1'),
        p + "element 1 is not closed: the file ends inside it",
    )
    assert_equal(
        _refusal('[{"a":[1}'),
        p + "element 1 is not closed: the file ends inside it",
    )
    var raw = "has a raw line break inside a string (JSON requires it escaped"
    raw += " as \\n)"
    assert_equal(_refusal('[{"a":"x\ny"}]'), p + "element 1 " + raw)
    assert_equal(_refusal('[{"a":1},{"a":"x\ry"}]'), p + "element 2 " + raw)
    assert_equal(_refusal('[{"a":"x\\\ny"}]'), p + "element 1 " + raw)
    assert_equal(
        _refusal('[{"a":1}] x'),
        p
        + "content after the array's closing ']': 'x'; the file must be one"
        " JSON array",
    )
    assert_equal(
        _refusal('[{"a":1}]\n[{"a":2}]'),
        p
        + "content after the array's closing ']': '['; the file must be one"
        " JSON array",
    )
    var hex = List[UInt8]()
    hex.extend(Span(_b("[{}] ")))
    hex.append(0x01)
    var msg = String()
    try:
        _ = json_array_to_lines(Span(hex))
    except e:
        msg = String(e)
    assert_equal(
        msg,
        p
        + "content after the array's closing ']': byte 0x01; the file must be"
        " one JSON array",
    )


def main() raises:
    test_text_is_array()
    test_flat_records_become_lines()
    test_pretty_printed_records_become_one_line_each()
    test_empty_array_has_no_lines()
    test_strings_with_brackets_and_quotes()
    test_byte_order_mark_and_whitespace()
    test_refusals_name_the_problem()
    print("test_json_array_records: all passed")
