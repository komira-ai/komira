# =============================================================================
# document -- the SCIP messages a file index holds, on the protobuf wire.
# =============================================================================
#
# The subset of SCIP (https://github.com/sourcegraph/scip, scip.proto at tag
# v0.10.0) that the knowledge graph reads, with SCIP's own field numbers:
#
#   Document           relative_path 1, occurrences 2, symbols 3, language 4,
#                      position_encoding 6
#   Occurrence         range 1, symbol 2, symbol_roles 3, enclosing_range 7
#   SymbolInformation  symbol 1, documentation 3, relationships 4, kind 5,
#                      display_name 6, enclosing_symbol 8
#   Relationship       symbol 1, is_reference 2, is_implementation 3,
#                      is_type_definition 4, is_definition 5
#
# Every other field (a Document's text, an Occurrence's typed ranges, syntax
# kind and diagnostics, a SymbolInformation's signature, anything a later SCIP
# adds) is kept as the bytes it arrived as, in arrival order, and written back
# after the known fields. So a document decoded and encoded again loses
# nothing this package does not model.
#
# Encoding is deterministic: the known fields in field-number order, a field at
# its proto3 default omitted, `range` and `enclosing_range` packed, a negative
# int32 as its ten-byte sign extension, then the kept bytes. Decoding takes a
# repeated int32 packed or not, and the last value of a singular field wins.

from protobuf import (
    PB_WIRE_LEN,
    PB_WIRE_VARINT,
    pb_write_bool_field,
    pb_write_message_field,
    pb_write_packed_varints,
    pb_write_string_field,
    pb_write_varint_field,
)

from .wire import (
    append_raw,
    expect_wire,
    int32_of,
    keep_raw,
    next_field,
    read_int32s,
    read_string,
    varint_of_int32,
)

# The SymbolRole bits of an Occurrence's `symbol_roles` (scip.proto, SymbolRole).
comptime SCIP_ROLE_DEFINITION: Int32 = 0x1
comptime SCIP_ROLE_IMPORT: Int32 = 0x2
comptime SCIP_ROLE_WRITE_ACCESS: Int32 = 0x4
comptime SCIP_ROLE_READ_ACCESS: Int32 = 0x8
comptime SCIP_ROLE_GENERATED: Int32 = 0x10
comptime SCIP_ROLE_TEST: Int32 = 0x20
comptime SCIP_ROLE_FORWARD_DEFINITION: Int32 = 0x40


def _write_int32_field(mut out: List[UInt8], number: Int, value: Int32):
    if value != 0:
        pb_write_varint_field(out, number, varint_of_int32(value))


def _write_packed_int32(mut out: List[UInt8], number: Int, values: List[Int32]):
    var wide = List[UInt64](capacity=len(values))
    for i in range(len(values)):
        wide.append(varint_of_int32(values[i]))
    pb_write_packed_varints(out, number, wide)


def _write_text(mut out: List[UInt8], number: Int, value: String):
    if value.byte_length() > 0:
        pb_write_string_field(out, number, value)


def _write_flag(mut out: List[UInt8], number: Int, value: Bool):
    if value:
        pb_write_bool_field(out, number, True)


struct ScipRelationship(Copyable, Movable):
    """`scip.Relationship`: how the symbol of a SymbolInformation relates to
    another symbol.

    Fields:
        symbol: The other symbol.
        is_reference: A reference to `symbol` is also one to this symbol.
        is_implementation: This symbol implements `symbol`.
        is_type_definition: `symbol` is this symbol's type.
        is_definition: This symbol defines `symbol`.
        unknown_fields: The fields this package does not model, as they arrived.
    """

    var symbol: String
    var is_reference: Bool
    var is_implementation: Bool
    var is_type_definition: Bool
    var is_definition: Bool
    var unknown_fields: List[UInt8]

    def __init__(out self):
        """A relationship with every field at its default."""
        self.symbol = String()
        self.is_reference = False
        self.is_implementation = False
        self.is_type_definition = False
        self.is_definition = False
        self.unknown_fields = List[UInt8]()

    def __init__(
        out self,
        var symbol: String,
        is_reference: Bool = False,
        is_implementation: Bool = False,
        is_type_definition: Bool = False,
        is_definition: Bool = False,
    ):
        """A relationship to `symbol` with the given flags."""
        self.symbol = symbol^
        self.is_reference = is_reference
        self.is_implementation = is_implementation
        self.is_type_definition = is_type_definition
        self.is_definition = is_definition
        self.unknown_fields = List[UInt8]()

    def encode(self) -> List[UInt8]:
        """The message's wire bytes (see the module header for the order)."""
        var out = List[UInt8]()
        _write_text(out, 1, self.symbol)
        _write_flag(out, 2, self.is_reference)
        _write_flag(out, 3, self.is_implementation)
        _write_flag(out, 4, self.is_type_definition)
        _write_flag(out, 5, self.is_definition)
        append_raw(out, self.unknown_fields)
        return out^

    @staticmethod
    def decode(b: Span[UInt8, _]) raises -> ScipRelationship:
        """The message whose wire bytes are all of `b`.

        Raises:
            An Error beginning `ScipError.MALFORMED` when `b` is not one.
        """
        comptime M = "Relationship"
        var r = ScipRelationship()
        var pos = 0
        while pos < len(b):
            var f = next_field(b, pos, M)
            pos = f.end
            if f.number == 1:
                r.symbol = read_string(b, f, M)
            elif f.number >= 2 and f.number <= 5:
                expect_wire(f, PB_WIRE_VARINT, M)
                var on = f.value != 0
                if f.number == 2:
                    r.is_reference = on
                elif f.number == 3:
                    r.is_implementation = on
                elif f.number == 4:
                    r.is_type_definition = on
                else:
                    r.is_definition = on
            else:
                keep_raw(b, f, r.unknown_fields)
        return r^


struct ScipSymbolInformation(Copyable, Movable):
    """`scip.SymbolInformation`: what a document says about one symbol.

    Fields:
        symbol: The symbol id.
        documentation: The documentation strings, in order.
        relationships: The symbol's relationships to other symbols.
        kind: The `SymbolInformation.Kind` value (0 when unspecified).
        display_name: The name to show for the symbol.
        enclosing_symbol: The symbol that encloses this one, for a local.
        unknown_fields: The fields this package does not model, as they arrived.
    """

    var symbol: String
    var documentation: List[String]
    var relationships: List[ScipRelationship]
    var kind: Int32
    var display_name: String
    var enclosing_symbol: String
    var unknown_fields: List[UInt8]

    def __init__(out self):
        """Information with every field at its default."""
        self.symbol = String()
        self.documentation = List[String]()
        self.relationships = List[ScipRelationship]()
        self.kind = 0
        self.display_name = String()
        self.enclosing_symbol = String()
        self.unknown_fields = List[UInt8]()

    def __init__(out self, var symbol: String, kind: Int32 = 0, var display_name: String = String()):
        """Information about `symbol`, of the given kind and display name."""
        self.symbol = symbol^
        self.documentation = List[String]()
        self.relationships = List[ScipRelationship]()
        self.kind = kind
        self.display_name = display_name^
        self.enclosing_symbol = String()
        self.unknown_fields = List[UInt8]()

    def encode(self) -> List[UInt8]:
        """The message's wire bytes (see the module header for the order)."""
        var out = List[UInt8]()
        _write_text(out, 1, self.symbol)
        for i in range(len(self.documentation)):
            pb_write_string_field(out, 3, self.documentation[i])
        for i in range(len(self.relationships)):
            pb_write_message_field(out, 4, self.relationships[i].encode())
        _write_int32_field(out, 5, self.kind)
        _write_text(out, 6, self.display_name)
        _write_text(out, 8, self.enclosing_symbol)
        append_raw(out, self.unknown_fields)
        return out^

    @staticmethod
    def decode(b: Span[UInt8, _]) raises -> ScipSymbolInformation:
        """The message whose wire bytes are all of `b`.

        Raises:
            An Error beginning `ScipError.MALFORMED` when `b` is not one.
        """
        comptime M = "SymbolInformation"
        var s = ScipSymbolInformation()
        var pos = 0
        while pos < len(b):
            var f = next_field(b, pos, M)
            pos = f.end
            if f.number == 1:
                s.symbol = read_string(b, f, M)
            elif f.number == 3:
                s.documentation.append(read_string(b, f, M))
            elif f.number == 4:
                expect_wire(f, PB_WIRE_LEN, M)
                s.relationships.append(ScipRelationship.decode(b[f.start : f.end]))
            elif f.number == 5:
                expect_wire(f, PB_WIRE_VARINT, M)
                s.kind = int32_of(f.value)
            elif f.number == 6:
                s.display_name = read_string(b, f, M)
            elif f.number == 8:
                s.enclosing_symbol = read_string(b, f, M)
            else:
                keep_raw(b, f, s.unknown_fields)
        return s^


struct ScipOccurrence(Copyable, Movable):
    """`scip.Occurrence`: one place in the document where a symbol occurs.

    Fields:
        range: `[start_line, start_character, end_character]`, or
            `[start_line, start_character, end_line, end_character]`, zero-based.
        symbol: The symbol id that occurs.
        symbol_roles: The `SCIP_ROLE_*` bits of the occurrence.
        enclosing_range: The range of the nearest enclosing definition, if any.
        unknown_fields: The fields this package does not model, as they arrived.
    """

    var range: List[Int32]
    var symbol: String
    var symbol_roles: Int32
    var enclosing_range: List[Int32]
    var unknown_fields: List[UInt8]

    def __init__(out self):
        """An occurrence with every field at its default."""
        self.range = List[Int32]()
        self.symbol = String()
        self.symbol_roles = 0
        self.enclosing_range = List[Int32]()
        self.unknown_fields = List[UInt8]()

    def __init__(out self, var range: List[Int32], var symbol: String, symbol_roles: Int32 = 0):
        """An occurrence of `symbol` at `range` with the given role bits."""
        self.range = range^
        self.symbol = symbol^
        self.symbol_roles = symbol_roles
        self.enclosing_range = List[Int32]()
        self.unknown_fields = List[UInt8]()

    def encode(self) -> List[UInt8]:
        """The message's wire bytes (see the module header for the order)."""
        var out = List[UInt8]()
        _write_packed_int32(out, 1, self.range)
        _write_text(out, 2, self.symbol)
        _write_int32_field(out, 3, self.symbol_roles)
        _write_packed_int32(out, 7, self.enclosing_range)
        append_raw(out, self.unknown_fields)
        return out^

    @staticmethod
    def decode(b: Span[UInt8, _]) raises -> ScipOccurrence:
        """The message whose wire bytes are all of `b`.

        Raises:
            An Error beginning `ScipError.MALFORMED` when `b` is not one.
        """
        comptime M = "Occurrence"
        var o = ScipOccurrence()
        var pos = 0
        while pos < len(b):
            var f = next_field(b, pos, M)
            pos = f.end
            if f.number == 1:
                read_int32s(b, f, o.range, M)
            elif f.number == 2:
                o.symbol = read_string(b, f, M)
            elif f.number == 3:
                expect_wire(f, PB_WIRE_VARINT, M)
                o.symbol_roles = int32_of(f.value)
            elif f.number == 7:
                read_int32s(b, f, o.enclosing_range, M)
            else:
                keep_raw(b, f, o.unknown_fields)
        return o^


struct ScipDocument(Copyable, Movable):
    """`scip.Document`: the index of one file.

    Fields:
        relative_path: The file's path from the project root, `/`-separated.
        occurrences: The occurrences in the file.
        symbols: The symbols the file defines.
        language: The language name, as SCIP's `Language` enum spells it.
        position_encoding: The `PositionEncoding` value of the ranges.
        unknown_fields: The fields this package does not model, as they arrived.
    """

    var relative_path: String
    var occurrences: List[ScipOccurrence]
    var symbols: List[ScipSymbolInformation]
    var language: String
    var position_encoding: Int32
    var unknown_fields: List[UInt8]

    def __init__(out self):
        """An empty document."""
        self.relative_path = String()
        self.occurrences = List[ScipOccurrence]()
        self.symbols = List[ScipSymbolInformation]()
        self.language = String()
        self.position_encoding = 0
        self.unknown_fields = List[UInt8]()

    def __init__(out self, var relative_path: String, var language: String):
        """An empty document for the file at `relative_path`."""
        self.relative_path = relative_path^
        self.occurrences = List[ScipOccurrence]()
        self.symbols = List[ScipSymbolInformation]()
        self.language = language^
        self.position_encoding = 0
        self.unknown_fields = List[UInt8]()

    def encode(self) -> List[UInt8]:
        """The message's wire bytes (see the module header for the order)."""
        var out = List[UInt8]()
        _write_text(out, 1, self.relative_path)
        for i in range(len(self.occurrences)):
            pb_write_message_field(out, 2, self.occurrences[i].encode())
        for i in range(len(self.symbols)):
            pb_write_message_field(out, 3, self.symbols[i].encode())
        _write_text(out, 4, self.language)
        _write_int32_field(out, 6, self.position_encoding)
        append_raw(out, self.unknown_fields)
        return out^

    @staticmethod
    def decode(b: Span[UInt8, _]) raises -> ScipDocument:
        """The message whose wire bytes are all of `b`.

        Raises:
            An Error beginning `ScipError.MALFORMED` when `b` is not one.
        """
        comptime M = "Document"
        var d = ScipDocument()
        var pos = 0
        while pos < len(b):
            var f = next_field(b, pos, M)
            pos = f.end
            if f.number == 1:
                d.relative_path = read_string(b, f, M)
            elif f.number == 2:
                expect_wire(f, PB_WIRE_LEN, M)
                d.occurrences.append(ScipOccurrence.decode(b[f.start : f.end]))
            elif f.number == 3:
                expect_wire(f, PB_WIRE_LEN, M)
                d.symbols.append(ScipSymbolInformation.decode(b[f.start : f.end]))
            elif f.number == 4:
                d.language = read_string(b, f, M)
            elif f.number == 6:
                expect_wire(f, PB_WIRE_VARINT, M)
                d.position_encoding = int32_of(f.value)
            else:
                keep_raw(b, f, d.unknown_fields)
        return d^
