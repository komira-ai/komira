# =============================================================================
# inference_lattice.mojo -- the type lattice of the JSON schema inferrer
# =============================================================================
#
# The internal tags a column (or a struct field) is inferred to, the join of
# two tags (`_promote_pair`), the classification of one scalar's bytes, and
# the names the inferrer's errors use for a tag. `schema_inference` walks the
# records with these; `nested_inference` keeps the fields of a struct column
# with the same tags.
# =============================================================================

from arrow.arrow_types import ArrowType

from json_index.structural_index import StructuralIndex
from jsonl.line_check import _byte_text


# =============================================================================
# Inferred-type lattice — internal representation
# =============================================================================
#
# We use a UInt8 tag rather than an enum so the per-column inferred
# state list is a flat List[UInt8] (cheap to mutate, no per-element
# heap). The tag maps to ArrowType as follows:

comptime INF_NULL: UInt8 = 0          # Lattice bottom — promotable
comptime INF_INT64: UInt8 = 1         # JSON Number, integer
comptime INF_FLOAT64: UInt8 = 2       # JSON Number, decimal / exponent
comptime INF_BOOL: UInt8 = 3          # true / false literal
comptime INF_STRING: UInt8 = 4        # JSON string literal
comptime INF_MIXED_STRING: UInt8 = 5  # Heterogeneous (raises; never
                                   # mapped to an Arrow type)
comptime INF_STRUCT: UInt8 = 6        # JSON object (its fields are kept apart,
                                   # by `nested_inference`)


@always_inline
def _inferred_to_arrow(tag: UInt8) -> ArrowType:
    """Map an internal lattice tag to the public ArrowType.

    Lattice tags map 1:1 to Arrow types except `INF_NULL`, which
    surfaces as `ArrowType.NULL` (all-null column — the wide-default
    lattice bottom; a future re-read promotes the column to whatever
    type non-null values resolve to)."""
    if tag == INF_INT64:
        return ArrowType.INT64
    elif tag == INF_FLOAT64:
        return ArrowType.FLOAT64
    elif tag == INF_BOOL:
        return ArrowType.BOOL
    elif tag == INF_STRING:
        return ArrowType.STRING
    elif tag == INF_STRUCT:
        return ArrowType.STRUCT
    elif tag == INF_MIXED_STRING:
        # Mixed-type columns cannot be materialized through the existing
        # parser path (the STRING-column-with-unquoted-scalar arm in
        # `columnar_materializer` raises), so reaching this
        # arm at schema-emit time is a programmer-error.
        # `_promote_pair` raises before we ever map MIXED to ArrowType.
        return ArrowType.STRING
    else:
        # INF_NULL — all-null column.
        return ArrowType.NULL


# =============================================================================
# Type promotion (lattice join)
# =============================================================================
#
# Combines the existing per-column inferred tag with the observed type
# from a new record:
#   * NULL is the bottom — any T promotes NULL to T (and back).
#   * Int64 + Float64 -> Float64 (the only allowed numeric widening).
#   * Same-type joins stay at that type.
#   * Cross-family (Int/Float vs Bool vs String) -> MIXED, which is
#     surfaced by raising at `infer_jsonl_schema` exit time.


@always_inline
def _promote_pair(curr: UInt8, observed: UInt8) raises -> UInt8:
    """Lattice join of `curr` (existing column tag) and `observed`
    (new record's value tag).

    Raises (with a helpful message) if the join would yield
    INF_MIXED_STRING — a mixed-type column cannot be materialized
    through the existing parsers, so the inferrer is the right place
    to surface the conflict. Callers can recover by supplying an
    explicit schema via `ctx.read_json_batch(path, schema)`."""
    if curr == observed:
        return curr
    # NULL is bottom — any non-NULL absorbs.
    if curr == INF_NULL:
        return observed
    if observed == INF_NULL:
        return curr
    # Int64 + Float64 -> Float64.
    if (curr == INF_INT64 and observed == INF_FLOAT64) or (
        curr == INF_FLOAT64 and observed == INF_INT64
    ):
        return INF_FLOAT64
    # Cross-family conflict.
    return INF_MIXED_STRING


# =============================================================================
# Scalar classification — peek-value-type
# =============================================================================
#
# Given a byte range [start, end) holding the scalar value (after
# whitespace trim), classify it as INT64 / FLOAT64 / BOOL / NULL.
# String values are classified separately at the structural-tape walk
# (TAG_QUOTE_OPEN at the value position bypasses this fn).


@always_inline
def _is_digit(b: UInt8) -> Bool:
    return b >= UInt8(0x30) and b <= UInt8(0x39)  # '0'..'9'


@always_inline
def _is_ws(b: UInt8) -> Bool:
    """Per RFC 8259 §2 JSON whitespace: space, tab, LF, CR."""
    return (
        b == UInt8(0x20)
        or b == UInt8(0x09)
        or b == UInt8(0x0A)
        or b == UInt8(0x0D)
    )


def _classify_scalar(bytes: Span[UInt8, _], start: Int, end: Int) raises -> UInt8:
    """Classify a scalar JSON value (number / true / false / null) in
    `bytes[start:end]` to an INF_* lattice tag.

    Whitespace at the boundaries is assumed already trimmed by the
    caller (the structural-index walker handles this).

    Raises if the scalar is unrecognized — surfaces the offending byte
    range so the user can inspect."""
    if end <= start:
        raise Error(
            "_classify_scalar: empty scalar at byte " + String(start)
        )
    var first = bytes[start]
    # Bool: 'true' (4 chars) or 'false' (5 chars).
    if first == UInt8(0x74):  # 't'
        return INF_BOOL
    if first == UInt8(0x66):  # 'f'
        return INF_BOOL
    # Null literal.
    if first == UInt8(0x6E):  # 'n'
        return INF_NULL
    # Number: starts with '-' or digit. Scan the byte range for `.` or
    # `e` / `E` to distinguish Int64 vs Float64.
    if first == UInt8(0x2D) or _is_digit(first):  # '-' or digit
        var has_float_marker = False
        for i in range(start, end):
            var b = bytes[i]
            if b == UInt8(0x2E) or b == UInt8(0x65) or b == UInt8(0x45):
                # '.' or 'e' or 'E'
                has_float_marker = True
                break
        if has_float_marker:
            return INF_FLOAT64
        return INF_INT64
    # Anything else is malformed JSON — the caller's structural walk
    # should have raised already, but defensively surface the issue.
    raise Error(
        "_classify_scalar: unrecognized scalar starting with "
        + _byte_text(first)
        + " at byte "
        + String(start)
    )


# =============================================================================
# Helpers
# =============================================================================


def _bytes_to_string(bytes: Span[UInt8, _], start: Int, end: Int) -> String:
    """Build a Mojo `String` from a byte range. No escape decoding
    (JSON key strings cannot contain `\\uXXXX` per RFC 8259 in a sane
    schema; non-ASCII bytes are valid UTF-8 and copied verbatim).

    A single bulk byte-slice copy via `String(unsafe_from_utf8=...)` — the
    same idiom the ORC / Avro readers use. A per-character
    `out += chr(Int(b))` loop would grow one heap String PER BYTE and
    RE-ENCODE bytes >127, mangling multi-byte UTF-8 keys; here raw bytes
    are preserved verbatim (correct UTF-8)."""
    return String(unsafe_from_utf8=bytes[start:end])


@always_inline
def _write_inferred_tag_name[W: Writer](mut writer: W, tag: UInt8):
    """WRITE what `_inferred_tag_name` returns. ⚠ THIS WRITES; IT DOES NOT RETURN.

    The arms live here so no string constant is ever SELECTED and
    returned. A literal-returning ladder lowers to two parallel
    (pointer, length) constant arrays whose two call-site references
    an `--emit shared-lib` link binds INDEPENDENTLY, and a shared library
    can bind such a pair CROSSED and take the host interpreter down with
    it."""
    if tag == INF_NULL:
        writer.write(String("NULL"))
        return
    elif tag == INF_INT64:
        writer.write(String("Int64"))
        return
    elif tag == INF_FLOAT64:
        writer.write(String("Float64"))
        return
    elif tag == INF_BOOL:
        writer.write(String("Bool"))
        return
    elif tag == INF_STRING:
        writer.write(String("String"))
        return
    elif tag == INF_STRUCT:
        writer.write(String("STRUCT"))
        return
    else:
        writer.write(String("MIXED"))
        return


@always_inline
def _inferred_tag_name(tag: UInt8) -> String:
    """Human-readable name for an internal lattice tag — used in the
    heterogeneous-type error message."""
    var out = String()
    _write_inferred_tag_name(out, tag)
    return out^


def _scalar_tag_at(
    bytes: Span[UInt8, _],
    ref idx: StructuralIndex,
    t: Int,
    colon_offset: Int,
    key_offset: Int,
) raises -> UInt8:
    """The tag of the scalar (number / true / false / null) that follows the
    colon at `colon_offset`. `t` is the tape position after the value (the
    scalar ends where the next structural token starts, or at the end of the
    input). `key_offset` names the key in the error for an empty value."""
    var next_tape_pos: Int
    if t < idx.size():
        next_tape_pos = Int(idx.offsets[t])
    else:
        next_tape_pos = len(bytes)
    var s_start = colon_offset + 1
    while s_start < next_tape_pos and _is_ws(bytes[s_start]):
        s_start += 1
    var s_end = next_tape_pos
    while s_end > s_start and _is_ws(bytes[s_end - 1]):
        s_end -= 1
    if s_end <= s_start:
        raise Error(
            "infer_jsonl_schema: empty scalar value after key at byte "
            + String(key_offset)
        )
    return _classify_scalar(bytes, s_start, s_end)


def _heterogeneous_error(name: String, existing: UInt8, observed: UInt8) -> String:
    """The refusal for a column (or `column.field`) whose records disagree on
    its type."""
    return (
        "infer_jsonl_schema: heterogeneous types for column '"
        + name
        + "' across records (existing="
        + _inferred_tag_name(existing)
        + ", observed="
        + _inferred_tag_name(observed)
        + "). Wide-default inference requires uniform types per column."
        + " Recovery: pass an explicit schema via"
        + " ctx.read_json_batch(path, schema)."
    )
