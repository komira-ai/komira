# =============================================================================
# nested_inference.mojo -- STRUCT columns in schema inference
# =============================================================================
#
# A record's value that is a JSON object infers a STRUCT column. Its fields
# are the union of the keys seen across the records, in first-seen order; each
# field is typed with the scalar lattice of `inference_lattice` (INT64 and
# FLOAT64 join to FLOAT64, null is the identity, a field that is only ever
# null stays NULL as a top-level all-null column does). Every field is
# nullable.
#
# `StructChildren` is the fields of one STRUCT column while the file is
# walked. The serial walk and each worker of the parallel walk fill one per
# column; `merge_partial_with_children_into` joins the workers' partials in
# file order, so the schema is the one the serial walk gives.
#
# What is refused, each naming the column (and field) and the byte offset:
#   - an object inside an object: only one level of nesting is inferred (the
#     engine's schema keeps a struct's fields as a flat list);
#   - an array value, in a column or in a field: LIST is not inferred;
#   - a STRUCT column whose objects never held a key (`{}` only): the fields
#     are unknown (DuckDB reads this as a MAP);
#   - a field whose records disagree on its type (`col.field`), or a column
#     that is an object in one record and a scalar in another.
# Each refusal says to pass an explicit schema via ctx.read_json_batch.
# =============================================================================

from arrow.arrow_types import ArrowType
from arrow.schema import Field, Schema, SchemaBuilder

from json_index.input_limits import check_json_column_count
from json_index.simd_primitives import (
    TAG_OPEN_BRACE,
    TAG_CLOSE_BRACE,
    TAG_OPEN_BRACKET,
    TAG_COLON,
    TAG_COMMA,
    TAG_QUOTE_OPEN,
    TAG_QUOTE_CLOSE,
)
from json_index.structural_index import StructuralIndex
from jsonl.inference_lattice import (
    INF_NULL,
    INF_STRING,
    INF_STRUCT,
    INF_MIXED_STRING,
    _bytes_to_string,
    _heterogeneous_error,
    _inferred_to_arrow,
    _promote_pair,
    _scalar_tag_at,
)
from jsonl.key_unescape import key_has_escape, unescape_key


comptime _EXPLICIT = " Pass an explicit schema via ctx.read_json_batch(path, schema)."


struct StructChildren(Movable):
    """The fields of one STRUCT column: names in first-seen order, and the
    lattice tag of each. Empty for a column that is not a STRUCT."""

    var names: List[String]
    var tags: List[UInt8]

    def __init__(out self):
        self.names = List[String]()
        self.tags = List[UInt8]()


def _lookup_or_insert(
    mut names: List[String],
    mut inferred: List[UInt8],
    var key: String,
) -> Int:
    """The index of `key` in `names`; when absent, append (`key`, INF_NULL)
    and return the new index."""
    var n = len(names)
    for i in range(n):
        if names[i] == key:
            return i
    names.append(key^)
    inferred.append(INF_NULL)
    return n


def array_value_error(name: String, offset: Int) -> String:
    """The refusal for an array value in column or field `name`."""
    return (
        "infer_jsonl_schema: '"
        + name
        + "' is an array at byte "
        + String(offset)
        + ": LIST inference is not supported."
        + _EXPLICIT
    )


def _key_text(key: List[UInt8]) -> String:
    return _bytes_to_string(Span(key), 0, len(key))


def _child_index(
    ref children: StructChildren, key: Span[UInt8, _]
) -> Int:
    """The position of the field spelled `key`, or -1."""
    for i in range(len(children.names)):
        var name = children.names[i].as_bytes()
        if len(name) != len(key):
            continue
        var same = True
        for j in range(len(key)):
            if name[j] != key[j]:
                same = False
                break
        if same:
            return i
    return -1


def infer_object_into(
    bytes: Span[UInt8, _],
    ref idx: StructuralIndex,
    mut t: Int,
    column: String,
    mut children: StructChildren,
) raises:
    """Fold the object that opens at tape position `t` into `children`, and
    leave `t` after its closing brace. `column` names the STRUCT column in
    errors."""
    var tape_len = idx.size()
    var key_buf = List[UInt8]()
    t += 1  # the opening brace
    while t < tape_len:
        var tag = idx.tags[t]
        if tag == TAG_CLOSE_BRACE:
            t += 1
            return
        if tag == TAG_COMMA:
            t += 1
            continue
        if tag != TAG_QUOTE_OPEN:
            raise Error(
                "infer_jsonl_schema: expected TAG_QUOTE_OPEN at tape"
                " position "
                + String(t)
                + ", got tag="
                + String(Int(tag))
            )
        var quote_open_offset = Int(idx.offsets[t])
        t += 1
        if t >= tape_len or idx.tags[t] != TAG_QUOTE_CLOSE:
            raise Error(
                "infer_jsonl_schema: missing TAG_QUOTE_CLOSE for key at byte "
                + String(quote_open_offset)
            )
        var key_start = quote_open_offset + 1
        var key_end = Int(idx.offsets[t])
        t += 1
        if t >= tape_len or idx.tags[t] != TAG_COLON:
            raise Error(
                "infer_jsonl_schema: expected TAG_COLON after key at byte "
                + String(quote_open_offset)
            )
        var colon_offset = Int(idx.offsets[t])
        t += 1
        if t >= tape_len:
            raise Error(
                "infer_jsonl_schema: truncated input (expected value after"
                " colon at byte "
                + String(colon_offset)
                + ")"
            )
        # The field is named by the text the key spells.
        if key_has_escape(bytes[key_start:key_end]):
            unescape_key(bytes[key_start:key_end], key_buf)
        else:
            key_buf.clear()
            key_buf.extend(bytes[key_start:key_end])
        var value_tag = idx.tags[t]
        var observed: UInt8
        if value_tag == TAG_QUOTE_OPEN:
            t += 1
            if t >= tape_len or idx.tags[t] != TAG_QUOTE_CLOSE:
                raise Error(
                    "infer_jsonl_schema: missing TAG_QUOTE_CLOSE for string"
                    " value at byte "
                    + String(quote_open_offset)
                )
            t += 1
            observed = INF_STRING
        elif value_tag == TAG_OPEN_BRACE:
            raise Error(
                "infer_jsonl_schema: '"
                + column
                + "."
                + _key_text(key_buf)
                + "' is an object inside an object at byte "
                + String(Int(idx.offsets[t]))
                + ": only one level of nesting is inferred."
                + _EXPLICIT
            )
        elif value_tag == TAG_OPEN_BRACKET:
            raise Error(
                array_value_error(
                    column + "." + _key_text(key_buf), Int(idx.offsets[t])
                )
            )
        else:
            observed = _scalar_tag_at(
                bytes, idx, t, colon_offset, quote_open_offset
            )
        var ki = _child_index(children, Span(key_buf))
        if ki < 0:
            ki = len(children.names)
            children.names.append(_key_text(key_buf))
            children.tags.append(INF_NULL)
            check_json_column_count(len(children.names))
        var promoted = _promote_pair(children.tags[ki], observed)
        if promoted == INF_MIXED_STRING:
            raise Error(
                _heterogeneous_error(
                    column + "." + children.names[ki], children.tags[ki], observed
                )
            )
        children.tags[ki] = promoted


def merge_struct_children(
    mut dst: StructChildren, src: StructChildren, column: String
) raises:
    """Join the fields of one worker's partial `src` of STRUCT column
    `column` into `dst`, in the order the serial walk would meet them."""
    for i in range(len(src.names)):
        var ki = _lookup_or_insert(dst.names, dst.tags, src.names[i].copy())
        var promoted = _promote_pair(dst.tags[ki], src.tags[i])
        if promoted == INF_MIXED_STRING:
            raise Error(
                _heterogeneous_error(
                    column + "." + dst.names[ki], dst.tags[ki], src.tags[i]
                )
            )
        dst.tags[ki] = promoted
    check_json_column_count(len(dst.names))


def merge_partial_with_children_into(
    mut dst_names: List[String],
    mut dst_inferred: List[UInt8],
    mut dst_children: List[StructChildren],
    src_names: List[String],
    src_inferred: List[UInt8],
    src_children: List[StructChildren],
) raises:
    """Join a worker's partial into the running accumulator: columns first
    seen in `src` are appended (file order keeps the serial first-seen order),
    tags join by the lattice, and the fields of a STRUCT column join by
    `merge_struct_children`. All the lists of one side are parallel."""
    for i in range(len(src_names)):
        var ki = _lookup_or_insert(
            dst_names, dst_inferred, src_names[i].copy()
        )
        if ki == len(dst_children):
            dst_children.append(StructChildren())
        var promoted = _promote_pair(dst_inferred[ki], src_inferred[i])
        if promoted == INF_MIXED_STRING:
            raise Error(
                _heterogeneous_error(
                    dst_names[ki], dst_inferred[ki], src_inferred[i]
                )
            )
        dst_inferred[ki] = promoted
        if src_inferred[i] == INF_STRUCT:
            merge_struct_children(
                dst_children[ki], src_children[i], dst_names[ki]
            )


def build_inferred_schema(
    names: List[String],
    inferred: List[UInt8],
    children: List[StructChildren],
    null_fields_as_string: Bool = True,
) raises -> Schema:
    """The schema of the inferred columns: one nullable field per column, in
    order. A STRUCT column carries its fields as children (a field null in
    every record is STRING, or NULL with `null_fields_as_string=False`, for a
    caller that merges it with other files' schemas first); one that never
    held a key is refused."""
    var sb = SchemaBuilder()
    for i in range(len(names)):
        var f = Field(names[i].copy(), _inferred_to_arrow(inferred[i]), True)
        if inferred[i] == INF_STRUCT:
            ref kids = children[i]
            if len(kids.names) == 0:
                raise Error(
                    "infer_jsonl_schema: column '"
                    + names[i]
                    + "' holds only empty objects, so its fields are unknown"
                    " (DuckDB reads this as a MAP)."
                    + _EXPLICIT
                )
            for c in range(len(kids.names)):
                # A field null in every record read has no type to infer;
                # it reads as STRING, whose values are all NULL (the struct
                # reader holds no NULL-typed field, and DuckDB's JSON type
                # has no counterpart here).
                var kt = kids.tags[c]
                if kt == INF_NULL and null_fields_as_string:
                    kt = INF_STRING
                f.add_child(kids.names[c], _inferred_to_arrow(kt), True)
        sb.add_field(f)
    return sb.build()


def struct_null_fields_as_string(schema: Schema) -> Schema:
    """`schema` with every NULL field of a STRUCT column made STRING, as
    `build_inferred_schema` types a field null in every record; every other
    column is unchanged."""
    var sb = SchemaBuilder()
    for i in range(schema.num_columns()):
        var f = schema.field_at_unchecked(i)
        if f.arrow_type != ArrowType.STRUCT:
            sb.add_field(f)
            continue
        var g = Field(f.name, ArrowType.STRUCT, f.nullable)
        for c in range(f.num_children()):
            var t = f.child_arrow_type(c)
            if t == ArrowType.NULL:
                t = ArrowType.STRING
            g.add_child(f.child_name(c), t, f.child_nullable(c))
        sb.add_field(g)
    return sb.build()
