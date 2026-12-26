# =============================================================================
# test_struct_inference.mojo -- STRUCT columns from JSON objects: inference
# (serial and parallel) and reading the inferred schema
# =============================================================================
#
#   * test_struct_fields_union_in_first_seen_order -- an object value infers
#     a STRUCT whose fields are the union of the keys over the records, in
#     first-seen order; an INT64 and a FLOAT64 field join to FLOAT64.
#   * test_null_and_absent_struct_keep_struct -- a null or an absent struct
#     in some records leaves the column a STRUCT, whichever record is first.
#   * test_all_null_field_reads_as_string_nulls -- a field null in every
#     record infers STRING and reads NULL in every row, beside a typed field.
#   * test_all_null_field_kept_null_until_made_string -- with
#     `null_fields_as_string=False` that field infers NULL, and
#     `struct_null_fields_as_string` makes it STRING, leaving the typed field,
#     a top-level NULL column and a scalar column as they were.
#   * test_escaped_field_key_named_by_spelling -- a field key with an escape
#     is named by the text it spells.
#   * test_malformed_struct_value_refused_at_its_token -- inside an object
#     value, a key that is not a string, a key with no closing quote, a key
#     with no colon, a colon with no value, and a string value with no
#     closing quote are each refused with the exact tape message.
#   * test_refusals_name_column_field_and_byte -- an array value in a column
#     or in a field, an object inside an object, and a struct column of only
#     `{}` are each refused with the exact message.
#   * test_conflicts_name_the_column_and_field -- a field typed differently
#     across records, and a column that is an object in one record and a
#     scalar in another (either order), are refused naming `col.field` or
#     the column and both types.
#   * test_merge_joins_struct_fields_in_file_order -- the join of two
#     workers' partials appends new fields after the earlier ones, promotes
#     shared ones, and refuses a field conflict.
#   * test_parallel_schema_equals_serial_with_struct -- on a file past the
#     parallel threshold the parallel inferrer's schema equals the serial
#     one, children included, when a later range brings a new field and a
#     wider type.
#   * test_parallel_field_conflict_refused_like_serial -- a field typed
#     differently in the two ranges is refused with the serial message.
#   * test_struct_values_read_serial_and_streamed -- infer then read:
#     values, a missing field reads NULL, a null or absent struct reads NULL,
#     identically through the serial and chunked readers.
#   * test_array_file_reads_like_jsonl -- an array file through
#     `json_array_to_lines`, inference and materialization gives the same
#     schema and rows as the JSON Lines of the same records.
# =============================================================================

from std.testing import assert_equal, assert_true

from arrow.arrow_types import ArrowType
from arrow.column import Column
from arrow.record_batch import RecordBatch
from arrow.schema import Schema
from byte_buffer.heap_region import HeapRegion
from runtime_paths import test_tmpdir

from jsonl.array_records import json_array_to_lines
from jsonl.columnar_materializer import materialize_jsonl_to_batch
from jsonl.inference_lattice import (
    INF_FLOAT64,
    INF_INT64,
    INF_NULL,
    INF_STRING,
    INF_STRUCT,
)
from jsonl.nested_inference import (
    StructChildren,
    merge_partial_with_children_into,
    struct_null_fields_as_string,
)
from jsonl.schema_inference import (
    _infer_partial_into,
    infer_jsonl_schema,
    infer_jsonl_schema_parallel_into,
)
from jsonl.streaming_source import read_jsonl_streamed_to_batches
from json_index.simd_primitives import TAG_COLON
from json_index.structural_index import (
    JsonlPartitions,
    StructuralIndex,
    build_structural_index,
)

comptime _EXPLICIT = " Pass an explicit schema via ctx.read_json_batch(path, schema)."
comptime _TAIL = (
    "). Wide-default inference requires uniform types per column. Recovery:"
    " pass an explicit schema via ctx.read_json_batch(path, schema)."
)


def _b(s: String) -> List[UInt8]:
    var out = List[UInt8]()
    out.extend(Span(s.as_bytes()))
    return out^


def _infer(text: String) raises -> Schema:
    return infer_jsonl_schema(Span(_b(text)))


def _refusal(text: String) raises -> String:
    var msg = String("not refused: ") + text
    try:
        _ = infer_jsonl_schema(Span(_b(text)))
    except e:
        msg = String(e)
    return msg


def _assert_child(
    s: Schema, col: Int, child: Int, name: String, at: ArrowType
) raises:
    var f = s.field_at(col)
    assert_equal(f.child_name(child), name)
    assert_true(f.child_arrow_type(child) == at)
    assert_true(f.child_nullable(child))


def _assert_same_schema(a: Schema, b: Schema) raises:
    assert_equal(a.num_columns(), b.num_columns())
    for c in range(a.num_columns()):
        assert_equal(String(a.field_name(c)), String(b.field_name(c)))
        assert_true(a.field_arrow_type(c) == b.field_arrow_type(c))
        var fa = a.field_at(c)
        var fb = b.field_at(c)
        assert_equal(fa.num_children(), fb.num_children())
        for k in range(fa.num_children()):
            assert_equal(fa.child_name(k), fb.child_name(k))
            assert_true(fa.child_arrow_type(k) == fb.child_arrow_type(k))
            assert_true(fa.child_nullable(k) == fb.child_nullable(k))


def test_struct_fields_union_in_first_seen_order() raises:
    var s = _infer(
        String('{"id":1,"u":{"name":"ana","age":30}}\n')
        + '{"id":2,"u":{"name":"bo"}}\n'
        + '{"id":3,"u":{"zip":"x","age":1.5}}\n'
    )
    assert_equal(s.num_columns(), 2)
    assert_true(s.field_arrow_type(0) == ArrowType.INT64)
    assert_equal(String(s.field_name(1)), "u")
    assert_true(s.field_arrow_type(1) == ArrowType.STRUCT)
    assert_true(s.field_at(1).nullable)
    assert_equal(s.field_at(1).num_children(), 3)
    _assert_child(s, 1, 0, "name", ArrowType.STRING)
    _assert_child(s, 1, 1, "age", ArrowType.FLOAT64)
    _assert_child(s, 1, 2, "zip", ArrowType.STRING)


def test_null_and_absent_struct_keep_struct() raises:
    var first_null = _infer('{"u":null}\n{"x":1}\n{"u":{"a":1}}\n')
    assert_equal(first_null.num_columns(), 2)
    assert_true(first_null.field_arrow_type(0) == ArrowType.STRUCT)
    _assert_child(first_null, 0, 0, "a", ArrowType.INT64)
    var last_null = _infer('{"u":{"a":1}}\n{"u":null}\n{"x":1}\n')
    assert_true(last_null.field_arrow_type(0) == ArrowType.STRUCT)
    assert_equal(last_null.field_at(0).num_children(), 1)
    var only_null = _infer('{"u":null}\n{"u":null}\n')
    assert_true(only_null.field_arrow_type(0) == ArrowType.NULL)


def test_all_null_field_reads_as_string_nulls() raises:
    var text = String('{"u":{"a":null,"b":1}}\n{"u":{"a":null}}\n')
    var s = _infer(text)
    assert_equal(s.field_at(0).num_children(), 2)
    _assert_child(s, 0, 0, "a", ArrowType.STRING)
    _assert_child(s, 0, 1, "b", ArrowType.INT64)
    var batch = materialize_jsonl_to_batch(Span(_b(text)), s.copy())
    var sa = batch.column_at(0).as_struct()
    assert_equal(batch.num_rows(), 2)
    assert_equal(_cell(sa.child_at(0), 0), "NULL")
    assert_equal(_cell(sa.child_at(0), 1), "NULL")
    assert_equal(_cell(sa.child_at(1), 0), "1")
    assert_equal(_cell(sa.child_at(1), 1), "NULL")


def test_all_null_field_kept_null_until_made_string() raises:
    var text = String('{"id":1,"n":null,"u":{"a":null,"b":1}}\n')
    var kept = infer_jsonl_schema(Span(_b(text)), null_fields_as_string=False)
    assert_equal(kept.num_columns(), 3)
    assert_equal(kept.field_at(2).num_children(), 2)
    _assert_child(kept, 2, 0, "a", ArrowType.NULL)
    _assert_child(kept, 2, 1, "b", ArrowType.INT64)
    var made = struct_null_fields_as_string(kept)
    _assert_same_schema(made, _infer(text))
    assert_true(made.field_arrow_type(0) == ArrowType.INT64)
    assert_true(made.field_arrow_type(1) == ArrowType.NULL)
    _assert_child(made, 2, 0, "a", ArrowType.STRING)
    _assert_child(made, 2, 1, "b", ArrowType.INT64)


def test_escaped_field_key_named_by_spelling() raises:
    var s = _infer('{"u":{"a\\u0062":1,"c\\"d":2}}\n{"u":{"ab":3}}\n')
    assert_equal(s.field_at(0).num_children(), 2)
    _assert_child(s, 0, 0, "ab", ArrowType.INT64)
    _assert_child(s, 0, 1, 'c"d', ArrowType.INT64)


def _tape_prefix(text: String, k: Int) raises -> StructuralIndex:
    """The first `k` tokens of the tape of `text`: a tape cut short."""
    var full = build_structural_index(text.as_bytes())
    var o = List[UInt32]()
    var t = List[UInt8]()
    for i in range(k):
        o.append(full.offsets[i])
        t.append(full.tags[i])
    return StructuralIndex(o^, t^)


def _tape_refusal(text: String, idx: StructuralIndex) raises -> String:
    var b = _b(text)
    var names = List[String]()
    var tags = List[UInt8]()
    var msg = String("not refused: ") + text
    try:
        _infer_partial_into(Span(b), idx, names, tags)
    except e:
        msg = String(e)
    return msg


def test_malformed_struct_value_refused_at_its_token() raises:
    var w = String("infer_jsonl_schema: ")
    assert_equal(
        _refusal('{"u":{1:2}}'),
        w + "expected TAG_QUOTE_OPEN at tape position 5, got tag="
        + String(Int(TAG_COLON)),
    )
    assert_equal(
        _refusal('{"u":{"a" 1}}'),
        w + "expected TAG_COLON after key at byte 6",
    )
    # `{"u":{"a":"b"}}`: the tape is { " " : { " " : " " } } at bytes
    # 0 1 3 4 5 6 8 9 10 12 13 14; cut it after the token named.
    var text = String('{"u":{"a":"b"}}')
    assert_equal(
        _tape_refusal(text, _tape_prefix(text, 6)),
        w + "missing TAG_QUOTE_CLOSE for key at byte 6",
    )
    assert_equal(
        _tape_refusal(text, _tape_prefix(text, 7)),
        w + "expected TAG_COLON after key at byte 6",
    )
    assert_equal(
        _tape_refusal(text, _tape_prefix(text, 8)),
        w + "truncated input (expected value after colon at byte 9)",
    )
    assert_equal(
        _tape_refusal(text, _tape_prefix(text, 9)),
        w + "missing TAG_QUOTE_CLOSE for string value at byte 6",
    )


def test_refusals_name_column_field_and_byte() raises:
    var list_msg = " is an array at byte "
    var list_tail = ": LIST inference is not supported." + _EXPLICIT
    assert_equal(
        _refusal('{"u":[1]}'),
        "infer_jsonl_schema: 'u'" + list_msg + "5" + list_tail,
    )
    assert_equal(
        _refusal('{"id":1}\n{"id":2,"tags":["a"]}'),
        "infer_jsonl_schema: 'tags'" + list_msg + "24" + list_tail,
    )
    assert_equal(
        _refusal('{"u":{"t":[1]}}'),
        "infer_jsonl_schema: 'u.t'" + list_msg + "10" + list_tail,
    )
    assert_equal(
        _refusal('{"u":{"a":1,"v":{"c":1}}}'),
        "infer_jsonl_schema: 'u.v' is an object inside an object at byte 16:"
        " only one level of nesting is inferred." + _EXPLICIT,
    )
    var empty = (
        "infer_jsonl_schema: column 'u' holds only empty objects, so its"
        " fields are unknown (DuckDB reads this as a MAP)."
        + _EXPLICIT
    )
    assert_equal(_refusal('{"u":{}}\n{"u":null}\n'), empty)
    assert_equal(_refusal('{"id":1,"u":{}}'), empty)


def test_conflicts_name_the_column_and_field() raises:
    assert_equal(
        _refusal('{"u":{"a":1}}\n{"u":{"a":"x"}}\n'),
        "infer_jsonl_schema: heterogeneous types for column 'u.a' across"
        " records (existing=Int64, observed=String" + _TAIL,
    )
    assert_equal(
        _refusal('{"u":{"a":true}}\n{"u":{"b":1}}\n{"u":{"a":2.5}}\n'),
        "infer_jsonl_schema: heterogeneous types for column 'u.a' across"
        " records (existing=Bool, observed=Float64" + _TAIL,
    )
    assert_equal(
        _refusal('{"u":{"a":1}}\n{"u":5}\n'),
        "infer_jsonl_schema: heterogeneous types for column 'u' across"
        " records (existing=STRUCT, observed=Int64" + _TAIL,
    )
    assert_equal(
        _refusal('{"u":"s"}\n{"u":{"a":1}}\n'),
        "infer_jsonl_schema: heterogeneous types for column 'u' across"
        " records (existing=String, observed=STRUCT" + _TAIL,
    )


def _children(names: List[String], tags: List[UInt8]) -> StructChildren:
    var c = StructChildren()
    c.names = names.copy()
    c.tags = tags.copy()
    return c^


def _merge_u(
    a_names: List[String],
    a_tags: List[UInt8],
    b_names: List[String],
    b_tags: List[UInt8],
    mut out: StructChildren,
) raises:
    var dn = List[String]()
    dn.append("u")
    var di = List[UInt8]()
    di.append(INF_STRUCT)
    var dc = List[StructChildren]()
    dc.append(_children(a_names, a_tags))
    var sn = List[String]()
    sn.append("u")
    var si = List[UInt8]()
    si.append(INF_STRUCT)
    var sc = List[StructChildren]()
    sc.append(_children(b_names, b_tags))
    merge_partial_with_children_into(dn, di, dc, sn, si, sc)
    out = _children(dc[0].names, dc[0].tags)


def test_merge_joins_struct_fields_in_file_order() raises:
    var an = List[String]()
    an.append("a")
    an.append("b")
    var at = List[UInt8]()
    at.append(INF_INT64)
    at.append(INF_NULL)
    var bn = List[String]()
    bn.append("c")
    bn.append("a")
    bn.append("b")
    var bt = List[UInt8]()
    bt.append(INF_STRING)
    bt.append(INF_FLOAT64)
    bt.append(INF_STRING)
    var out = StructChildren()
    _merge_u(an, at, bn, bt, out)
    assert_equal(len(out.names), 3)
    assert_equal(out.names[0], "a")
    assert_equal(out.names[1], "b")
    assert_equal(out.names[2], "c")
    assert_equal(Int(out.tags[0]), Int(INF_FLOAT64))
    assert_equal(Int(out.tags[1]), Int(INF_STRING))
    assert_equal(Int(out.tags[2]), Int(INF_STRING))
    var msg = String("not refused")
    try:
        var clash = StructChildren()
        var cn = List[String]()
        cn.append("a")
        var ct = List[UInt8]()
        ct.append(INF_STRING)
        _merge_u(an, at, cn, ct, clash)
    except e:
        msg = String(e)
    assert_equal(
        msg,
        "infer_jsonl_schema: heterogeneous types for column 'u.a' across"
        " records (existing=Int64, observed=String" + _TAIL,
    )


# --- files past the parallel threshold ---------------------------------------


def _pad() -> String:
    var pad = String()
    for _ in range(1000):
        pad += "x"
    return pad^


def _big_struct_lines(second_a: String) -> List[UInt8]:
    # Lines `{"id":i,"p":"<1000 bytes>","u":{"a":i,"b":"s"}}` past the
    # threshold, then lines for the second range: a field `a` of
    # `second_a`'s type, a new field `z`, a null struct and an absent one.
    var out = List[UInt8]()
    var pad = _pad()
    var i = 0
    while len(out) <= 4 * 1024 * 1024:
        var line = String('{"id":') + String(i) + ',"p":"' + pad
        line += '","u":{"a":' + String(i) + ',"b":"s"}}\n'
        out.extend(Span(line.as_bytes()))
        i += 1
    var tail = String('{"id":-1,"u":{"a":') + second_a + ',"z":true}}\n'
    tail += '{"id":-2,"u":null}\n{"id":-3}\n'
    out.extend(Span(tail.as_bytes()))
    return out^


def _empty_partitions() -> JsonlPartitions:
    return JsonlPartitions(
        los=List[Int](), his=List[Int](), indices=List[StructuralIndex]()
    )


def test_parallel_schema_equals_serial_with_struct() raises:
    var big = _big_struct_lines("0.5")
    var serial = infer_jsonl_schema(Span(big))
    var parts = _empty_partitions()
    var parallel = infer_jsonl_schema_parallel_into(Span(big), parts, 2)
    assert_equal(len(parts.indices), 2)
    _assert_same_schema(serial, parallel)
    assert_equal(serial.num_columns(), 3)
    assert_true(serial.field_arrow_type(2) == ArrowType.STRUCT)
    assert_equal(serial.field_at(2).num_children(), 3)
    _assert_child(parallel, 2, 0, "a", ArrowType.FLOAT64)
    _assert_child(parallel, 2, 1, "b", ArrowType.STRING)
    _assert_child(parallel, 2, 2, "z", ArrowType.BOOL)


def test_parallel_field_conflict_refused_like_serial() raises:
    var big = _big_struct_lines('"x"')
    var expect = (
        "infer_jsonl_schema: heterogeneous types for column 'u.a' across"
        " records (existing=Int64, observed=String" + _TAIL
    )
    var serial_msg = String("not refused")
    try:
        _ = infer_jsonl_schema(Span(big))
    except e:
        serial_msg = String(e)
    assert_equal(serial_msg, expect)
    var parallel_msg = String("not refused")
    try:
        var parts = _empty_partitions()
        _ = infer_jsonl_schema_parallel_into(Span(big), parts, 2)
    except e:
        parallel_msg = String(e)
    assert_true(expect in parallel_msg, parallel_msg)


# --- reading the inferred schema ---------------------------------------------


def _cell(ref col: Column[HeapRegion], r: Int) raises -> String:
    if col.is_null_at(r):
        return "NULL"
    if col.arrow_type == ArrowType.INT64:
        return String(Int(col.as_primitive[DType.int64]().get(r)))
    if col.arrow_type == ArrowType.FLOAT64:
        return String(col.as_primitive[DType.float64]().get(r))
    if col.arrow_type == ArrowType.BOOL:
        return String(col.as_boolean().get(r))
    return col.as_string().get(r)


def _dump(batch: RecordBatch, struct_col: Int) raises -> List[String]:
    """One text per row: the first column, then the struct column as `NULL`
    or `{field,field,...}` (each field `NULL` when null)."""
    var rows = List[String]()
    var sa = batch.column_at(struct_col).as_struct()
    for r in range(batch.num_rows()):
        var text = _cell(batch.column_at(0), r) + "|"
        if sa.is_null(r):
            text += "NULL"
        else:
            text += "{"
            for c in range(sa.num_fields()):
                if c > 0:
                    text += ","
                text += _cell(sa.child_at(c), r)
            text += "}"
        rows.append(text^)
    return rows^


def _join(rows: List[String]) -> String:
    var out = String()
    for i in range(len(rows)):
        if i > 0:
            out += ";"
        out += rows[i]
    return out^


def _records() -> String:
    return (
        String('{"id":1,"user":{"name":"ana","age":30}}\n')
        + '{"id":2,"user":{"name":"bo"}}\n'
        + '{"id":3,"user":null}\n'
        + '{"id":4}\n'
        + '{"id":5,"user":{"age":7,"name":null}}\n'
    )


comptime _EXPECTED = "1|{ana,30};2|{bo,NULL};3|NULL;4|NULL;5|{NULL,7}"


def _assert_user_schema(s: Schema) raises:
    assert_equal(s.num_columns(), 2)
    assert_true(s.field_arrow_type(0) == ArrowType.INT64)
    assert_equal(String(s.field_name(1)), "user")
    assert_true(s.field_arrow_type(1) == ArrowType.STRUCT)
    assert_equal(s.field_at(1).num_children(), 2)
    _assert_child(s, 1, 0, "name", ArrowType.STRING)
    _assert_child(s, 1, 1, "age", ArrowType.INT64)


def test_struct_values_read_serial_and_streamed() raises:
    var text = _records()
    var bytes = _b(text)
    var schema = infer_jsonl_schema(Span(bytes))
    _assert_user_schema(schema)
    var serial = materialize_jsonl_to_batch(Span(bytes), schema.copy())
    assert_equal(_join(_dump(serial, 1)), _EXPECTED)
    var sa = serial.column_at(1).as_struct()
    assert_equal(sa.null_count, 2)
    var path = test_tmpdir() + "/struct_records.jsonl"
    with open(path, "w") as f:
        f.write(text)
    var batches = read_jsonl_streamed_to_batches(path, schema.copy(), 64)
    assert_true(len(batches) > 1)
    var rows = List[String]()
    for i in range(len(batches)):
        rows.extend(_dump(batches[i], 1))
    assert_equal(_join(rows), _EXPECTED)


def test_array_file_reads_like_jsonl() raises:
    var array = String('[\n  {"id": 1, "user": {"name": "ana", "age": 30}},\n')
    array += '  {\n    "id": 2,\n    "user": {"name": "bo"}\n  },\n'
    array += '  {"id": 3, "user": null},\n  {"id": 4},\n'
    array += '  {"id": 5, "user": {"age": 7, "name": null}}\n]\n'
    var lines = json_array_to_lines(Span(_b(array)))
    var from_array_schema = infer_jsonl_schema(Span(lines))
    _assert_user_schema(from_array_schema)
    var from_array = materialize_jsonl_to_batch(
        Span(lines), from_array_schema.copy()
    )
    assert_equal(_join(_dump(from_array, 1)), _EXPECTED)
    var jsonl = _b(_records())
    var jsonl_schema = infer_jsonl_schema(Span(jsonl))
    _assert_same_schema(from_array_schema, jsonl_schema)
    var from_jsonl = materialize_jsonl_to_batch(Span(jsonl), jsonl_schema^)
    assert_equal(_join(_dump(from_jsonl, 1)), _join(_dump(from_array, 1)))


def main() raises:
    test_struct_fields_union_in_first_seen_order()
    test_null_and_absent_struct_keep_struct()
    test_all_null_field_reads_as_string_nulls()
    test_all_null_field_kept_null_until_made_string()
    test_escaped_field_key_named_by_spelling()
    test_malformed_struct_value_refused_at_its_token()
    test_refusals_name_column_field_and_byte()
    test_conflicts_name_the_column_and_field()
    test_merge_joins_struct_fields_in_file_order()
    test_parallel_schema_equals_serial_with_struct()
    test_parallel_field_conflict_refused_like_serial()
    test_struct_values_read_serial_and_streamed()
    test_array_file_reads_like_jsonl()
    print("test_struct_inference: all passed")
