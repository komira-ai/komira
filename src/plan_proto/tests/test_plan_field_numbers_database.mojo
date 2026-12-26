# =============================================================================
# test_plan_field_numbers_database.mojo
# =============================================================================
#
# THE FIELD-NUMBER CENSUS of `komira.plan.v1`'s database write target:
# WireDatabaseTable, and the `database` arm (field 14) of the oneof
# `WireWriteTarget.destination`. How a message is pinned, and why, is in the
# header of test_plan_field_numbers_scan.mojo; the helpers are restated here,
# since a welded test is one source file. The test writes a record per field
# of WireDatabaseTable under its ledger number with a value no other field
# holds, reads every field back by name, and re-encodes to the same records
# (canonical form, `_same`). The arm is written alone as field 14 and must
# decode as the second arm of the oneof (`_oneof0_case == 2`); with both
# arms on the wire the last one seen wins. `WireWriteTarget.path` and the
# rest of the write target are pinned by test_plan_field_numbers_plan.mojo.
# =============================================================================

from std.testing import assert_equal, assert_true

from proto_codec import decode_proto, encode_proto
from plan_proto.plan import WireDatabaseTable, WireWriteTarget


# ---- the ledger ---------------------------------------------------------------


struct _Ledger(Movable):
    """This file's census rows, `<Message>.<field> <number>` or
    `<Enum>.<VALUE> <number>`, read from `LEDGER`. Every hand-written record
    takes its number from here and marks its row; `check_all_hit` then
    refuses a row no test wrote."""

    var names: List[String]
    var numbers: List[Int]
    var hits: List[Int]

    def __init__(out self, text: String) raises:
        self.names = List[String]()
        self.numbers = List[Int]()
        self.hits = List[Int]()
        for raw in text.split("\n"):
            var line = String(String(raw).strip())
            if line.byte_length() == 0:
                continue
            var parts = line.split(" ")
            if len(parts) != 2:
                raise Error("malformed ledger row: `" + line + "`")
            var name = String(parts[0])
            for i in range(len(self.names)):
                if self.names[i] == name:
                    raise Error("ledger row listed twice: " + name)
            self.names.append(name)
            self.numbers.append(Int(String(parts[1])))
            self.hits.append(0)

    def number(mut self, name: String) raises -> Int:
        for i in range(len(self.names)):
            if self.names[i] == name:
                self.hits[i] += 1
                return self.numbers[i]
        raise Error("no ledger row for " + name)

    def check_all_hit(self) raises:
        var missed = String("")
        for i in range(len(self.names)):
            if self.hits[i] == 0:
                missed += " " + self.names[i]
        assert_equal(missed, "", "ledger rows no test wrote")


# ---- a hand-written wire stream ---------------------------------------------------

comptime _VARINT = 0
comptime _LEN = 2


def _varint(mut b: List[UInt8], v: UInt64):
    var x = v
    while x >= 0x80:
        b.append(UInt8((x & 0x7F) | 0x80))
        x >>= 7
    b.append(UInt8(x))


def _tag(mut b: List[UInt8], field: Int, wire_type: Int):
    _varint(b, UInt64((field << 3) | wire_type))


def _raw_u(mut b: List[UInt8], field: Int, v: UInt64):
    _tag(b, field, _VARINT)
    _varint(b, v)


def _raw_s(mut b: List[UInt8], field: Int, s: String):
    _tag(b, field, _LEN)
    _varint(b, UInt64(s.byte_length()))
    for c in s.as_bytes():
        b.append(c)


def _raw_m(mut b: List[UInt8], field: Int, m: List[UInt8]):
    _tag(b, field, _LEN)
    _varint(b, UInt64(len(m)))
    for i in range(len(m)):
        b.append(m[i])


def _u(mut L: _Ledger, mut b: List[UInt8], q: String, v: UInt64) raises:
    """A varint record of `q` (an unsigned, a bool, an enum)."""
    _raw_u(b, L.number(q), v)




def _s(mut L: _Ledger, mut b: List[UInt8], q: String, s: String) raises:
    _raw_s(b, L.number(q), s)


def _m(mut L: _Ledger, mut b: List[UInt8], q: String, m: List[UInt8]) raises:
    _raw_m(b, L.number(q), m)


def _hex(b: List[UInt8]) -> String:
    var out = String("")
    for i in range(len(b)):
        out += hex(Int(b[i])) + " "
    return out


# ⚠ THE GENERATED BINARY ENCODER WRITES PROTO3 ZERO VALUES (every scalar at
# its default) and writes a message's oneof after its plain fields. Both
# sides are compared in a canonical form: zero-valued records dropped
# (recursively), each level's records sorted stably by field number (a
# repeated field keeps its order). Every value this census writes is non-zero
# except false elements of repeated bools and the zero value of each enum,
# which the named assertions hold instead. A zero-length record is dropped
# too, so whether an absent message field writes nothing is held in exact
# bytes by `test_envelope_presence` (test_plan_field_numbers_plan.mojo).




def _read_varint(b: List[UInt8], mut pos: Int, mut ok: Bool) -> UInt64:
    var v: UInt64 = 0
    var shift: UInt64 = 0
    while pos < len(b) and shift < 64:
        var c = b[pos]
        pos += 1
        v |= UInt64(c & 0x7F) << shift
        if (c & 0x80) == 0:
            return v
        shift += 7
    ok = False
    return v


def _canon(b: List[UInt8], mut out: List[UInt8]) -> Bool:
    var fields = List[Int]()
    var records = List[List[UInt8]]()
    if not _canon_records(b, fields, records):
        return False
    var order = List[Int]()
    for i in range(len(fields)):
        var j = len(order)
        order.append(i)
        while j > 0 and fields[order[j - 1]] > fields[i]:
            order[j] = order[j - 1]
            j -= 1
        order[j] = i
    for k in range(len(order)):
        ref rec = records[order[k]]
        for x in range(len(rec)):
            out.append(rec[x])
    return True


def _canon_records(
    b: List[UInt8], mut fields: List[Int], mut records: List[List[UInt8]]
) -> Bool:
    var pos = 0
    var ok = True
    while pos < len(b):
        var tag = _read_varint(b, pos, ok)
        if not ok or (tag >> 3) == 0:
            return False
        var wt = Int(tag & 7)
        var rec = List[UInt8]()
        _varint(rec, tag)
        var keep = False
        if wt == _VARINT:
            var v = _read_varint(b, pos, ok)
            if not ok:
                return False
            keep = v != 0
            _varint(rec, v)
        elif wt == _LEN:
            var n = Int(_read_varint(b, pos, ok))
            if not ok or pos + n > len(b):
                return False
            var content = List[UInt8]()
            for k in range(n):
                content.append(b[pos + k])
            pos += n
            var inner = List[UInt8]()
            if not _canon(content, inner):
                inner = content^
            keep = len(inner) > 0
            _varint(rec, UInt64(len(inner)))
            for k in range(len(inner)):
                rec.append(inner[k])
        elif wt == 1 or wt == 5:
            var width = 8 if wt == 1 else 4
            if pos + width > len(b):
                return False
            for k in range(width):
                if b[pos + k] != 0:
                    keep = True
                rec.append(b[pos + k])
            pos += width
        else:
            return False
        if keep:
            fields.append(Int(tag >> 3))
            records.append(rec^)
    return True


def _same(got: List[UInt8], want: List[UInt8], what: String) raises:
    var cg = List[UInt8]()
    var cw = List[UInt8]()
    assert_true(_canon(got, cg), what + ": the re-encoding does not parse")
    assert_true(_canon(want, cw), what + ": the hand-written bytes do not parse")
    assert_equal(
        _hex(cg),
        _hex(cw),
        what
        + ": re-encoding the decoded message does not give the hand-written"
        + " records back, so a field number or wire type moved",
    )


def test_database_target(mut L: _Ledger) raises:
    """The database arm of `WireWriteTarget.destination`, every field of
    `WireDatabaseTable` in exact bytes, and the oneof's last-arm-wins rule."""
    var d = List[UInt8]()
    _u(L, d, "WireDatabaseTable.kind", 2)
    _s(L, d, "WireDatabaseTable.path", "/data/app.db")
    _s(L, d, "WireDatabaseTable.host", "db.example")
    _u(L, d, "WireDatabaseTable.port", 5432)
    _s(L, d, "WireDatabaseTable.database", "app")
    _u(L, d, "WireDatabaseTable.tls", 2)
    _s(L, d, "WireDatabaseTable.schema", "public")
    _s(L, d, "WireDatabaseTable.table", "orders")
    _u(L, d, "WireDatabaseTable.mode", 4)
    # The access message is written with its raw number, as a value: the rows
    # of WireSourceAccess are in test_plan_field_numbers_scan.mojo.
    var acc = List[UInt8]()
    _raw_s(acc, 1, "pg-main")
    _m(L, d, "WireDatabaseTable.access", acc)
    var t = decode_proto[WireDatabaseTable](d.copy())
    assert_equal(t.kind.number(), 2, "WireDatabaseTable: kind")
    assert_equal(t.path, "/data/app.db", "WireDatabaseTable: path")
    assert_equal(t.host, "db.example", "WireDatabaseTable: host")
    assert_equal(t.port, UInt32(5432), "WireDatabaseTable: port")
    assert_equal(t.database, "app", "WireDatabaseTable: database")
    assert_equal(t.tls.number(), 2, "WireDatabaseTable: tls")
    assert_equal(t.schema, "public", "WireDatabaseTable: schema")
    assert_equal(t.table, "orders", "WireDatabaseTable: table")
    assert_equal(t.mode.number(), 4, "WireDatabaseTable: mode")
    assert_equal(t.access.value().credential, "pg-main", "WireDatabaseTable: access")
    _same(encode_proto(t), d, "WireDatabaseTable")

    # The arm alone: field 14, the second arm of the oneof.
    var w = List[UInt8]()
    _m(L, w, "WireWriteTarget.database", d)
    var wt = decode_proto[WireWriteTarget](w.copy())
    assert_equal(wt._oneof0_case, 2, "WireWriteTarget: the database arm is the second arm")
    assert_true(not Bool(wt.path), "WireWriteTarget: the path arm stays unset")
    assert_equal(wt.database.value().table, "orders", "WireWriteTarget: database.table")
    _same(encode_proto(wt), w, "WireWriteTarget: the database arm re-encodes as field 14")

    # Both arms on the wire: the last one seen wins and the other is dropped.
    var both = List[UInt8]()
    # The path arm is written with its raw number, as a value: its row is in
    # test_plan_field_numbers_plan.mojo.
    _raw_s(both, 1, "out.parquet")
    _m(L, both, "WireWriteTarget.database", d)
    var last = decode_proto[WireWriteTarget](both.copy())
    assert_equal(last._oneof0_case, 2, "WireWriteTarget: the later arm wins")
    _same(encode_proto(last), w, "WireWriteTarget: only the winning arm is written")


def main() raises:
    print("test_plan_field_numbers_database: the database write target census")
    var L = _Ledger(LEDGER)
    test_database_target(L)
    L.check_all_hit()
    print("ALL", len(L.names), "database write target FIELDS PINNED")


# ---- THE LEDGER: the database arm and every field of WireDatabaseTable ------------
# Change a number here only with the .proto, and only one no released
# format_version carries: a released number is permanent.

comptime LEDGER = """
WireWriteTarget.database 14
WireDatabaseTable.kind 1
WireDatabaseTable.path 2
WireDatabaseTable.host 3
WireDatabaseTable.port 4
WireDatabaseTable.database 5
WireDatabaseTable.tls 6
WireDatabaseTable.schema 7
WireDatabaseTable.table 8
WireDatabaseTable.mode 9
WireDatabaseTable.access 10
"""
