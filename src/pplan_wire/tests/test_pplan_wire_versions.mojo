# =============================================================================
# test_pplan_wire_versions.mojo: the format versions the reader accepts.
#
# The writer writes version 3; the reader reads versions 2 and 3. The version 2
# goldens in `tests/fixtures/golden_v2/` are the bytes the previous release's
# writer produced (a scalar ends at `dec256_high_hi`); the version 3 goldens in
# `tests/fixtures/golden/` are what this release writes (a scalar ends with its
# `ts_tz` string).
# =============================================================================

from std.memory import bitcast
from std.testing import assert_equal, assert_true

from arrow.schema import Field
from containers.slab import Slab
from plan_expr.expr import (
    Expr,
    BIN_ADD,
    BIN_AND,
    BIN_EQ,
    BIN_GT,
    BIN_NE,
    EXPR_ZONE_CONVERT,
    UN_IS_NOT_NULL,
    UN_NOT,
)
from plan_expr.fs_descriptor_pod import FsDescriptorPod, FS_SCHEME_S3
from plan_expr.scalar_value import (
    ScalarValue,
    SCALAR_KIND_DATE32,
    SCALAR_KIND_TIMESTAMP,
    SCALAR_TIME_UNIT_NANO,
)
from plan_ir.logical_plan import ExprArray
from physical_plan.physical_plan import (
    MorselOp,
    ParquetRowWindow,
    ParquetSourceData,
)
from pplan_wire import (
    PPLAN_WIRE_BAD_ENUM,
    PPLAN_WIRE_BAD_VERSION,
    PPLAN_WIRE_FORMAT_VERSION,
    PPLAN_WIRE_OLDEST_READ_VERSION,
    PPLAN_WIRE_UNSUPPORTED_EXPR_TAG,
    pplan_fields_equal,
    pplan_from_bytes,
    pplan_to_bytes,
)


comptime _V2_DIR: String = "src/pplan_wire/tests/fixtures/golden_v2/"
comptime _V3_DIR: String = "src/pplan_wire/tests/fixtures/golden/"


def _hex_value(c: UInt8) raises -> UInt8:
    if c >= UInt8(ord("0")) and c <= UInt8(ord("9")):
        return c - UInt8(ord("0"))
    if c >= UInt8(ord("a")) and c <= UInt8(ord("f")):
        return c - UInt8(ord("a")) + UInt8(10)
    raise Error("pplan_wire versions: a `.hex` fixture holds a non-hex byte")


def _read_hex(path: String) raises -> List[UInt8]:
    var text = String("")
    var found = False
    try:
        with open(path, "r") as f:
            text = f.read()
            found = True
    except:
        pass
    if not found:
        raise Error(
            "pplan_wire versions: fixture `" + path + "` is MISSING (declare it"
            + " as test data in BUCK)."
        )
    var nibbles = List[UInt8]()
    var b = text.as_bytes()
    for i in range(len(b)):
        if b[i] == UInt8(ord("\n")):
            continue
        nibbles.append(_hex_value(b[i]))
    if len(nibbles) % 2 != 0:
        raise Error("pplan_wire versions: `" + path + "` has an odd digit count")
    var out = List[UInt8]()
    for i in range(0, len(nibbles), 2):
        out.append((nibbles[i] << 4) | nibbles[i + 1])
    return out^


# ---- The corpus plans, with NAIVE scalars: what a version 2 plan means --------


struct _Plan(Movable):
    var pq: ParquetSourceData
    var ops: Slab[MorselOp]

    def __init__(out self, var pq: ParquetSourceData, var ops: Slab[MorselOp]):
        self.pq = pq^
        self.ops = ops^


def _source_bare() -> ParquetSourceData:
    return ParquetSourceData(
        String("bare.parquet"),
        None,
        None,
        List[Field](),
        None,
        FsDescriptorPod.local(),
        False,
        List[String](),
        None,
        False,
    )


def _source_full() -> ParquetSourceData:
    var proj = List[String]()
    proj.append(String("id"))
    proj.append(String("amount"))
    var paths = List[String]()
    paths.append(String("part-0.parquet"))
    paths.append(String("part-1.parquet"))
    var pushed = Expr.binary(
        BIN_GT,
        Expr.col_ref(String("amount")),
        Expr.literal(ScalarValue.from_int(100)),
    )
    return ParquetSourceData(
        String("s3://lake/events/"),
        Optional[List[String]](proj^),
        Optional[Expr](pushed^),
        List[Field](),
        None,
        FsDescriptorPod.cloud(FS_SCHEME_S3, String("lake"), 7),
        True,
        paths^,
        Optional[ParquetRowWindow](ParquetRowWindow(11, 22)),
        True,
    )


def _filter_ops(mut ops: Slab[MorselOp]):
    var join_eq = Expr.binary(
        BIN_EQ, Expr.left(String("k")), Expr.right(String("k"))
    )
    var not_null = Expr.unary(UN_IS_NOT_NULL, Expr.col_ref(String("v")))
    ops.append(MorselOp.filter(Expr.binary(BIN_AND, join_eq^, not_null^)))
    ops.append(MorselOp.filter(Expr.unary(UN_NOT, Expr.col_ref(String("flag")))))


def _project_op() -> MorselOp:
    var exprs = ExprArray()
    exprs.append(Expr.col_ref(String("a")))
    exprs.append(
        Expr.alias(
            Expr.binary(
                BIN_ADD,
                Expr.col_ref(String("b")),
                Expr.literal(ScalarValue.from_int(1)),
            ),
            String("b_plus_1"),
        )
    )
    var names = List[String]()
    names.append(String("a"))
    names.append(String("b_plus_1"))
    return MorselOp.project(exprs^, names^, reorders_only=True)


def _naive_scalar_every_field() -> ScalarValue:
    var s = ScalarValue()
    s.dtype = DType.int64
    s.int_val = Int64(-2)
    s.float_val = bitcast[DType.float64](UInt64(0x7FF8000000000ABC))
    s.string_val = String("naïve")
    s.bool_val = True
    s._kind = SCALAR_KIND_TIMESTAMP
    s.dec128_high = Int64(-3)
    s.dec128_low = Int64(0x0102030405060708)
    s.dec128_precision = 38
    s.dec128_scale = 9
    s.date32_val = Int32(-719162)
    s.ts_micros = Int64(1700000000000000)
    s.null_dtype = DType.float32
    s.iv_months = Int32(-14)
    s.iv_days = Int32(45)
    s.iv_nanos = Int64(-5)
    s.time_unit = SCALAR_TIME_UNIT_NANO
    s.dec256_high_lo = Int64(-6)
    s.dec256_high_hi = Int64(7)
    return s^


def _corpus(name: String) raises -> _Plan:
    var ops = Slab[MorselOp]()
    if name == "scan_bare":
        return _Plan(_source_bare(), ops^)
    if name == "scan_full":
        return _Plan(_source_full(), ops^)
    if name == "filter":
        _filter_ops(ops)
        return _Plan(_source_bare(), ops^)
    if name == "project":
        ops.append(_project_op())
        return _Plan(_source_bare(), ops^)
    if name == "limit":
        ops.append(MorselOp.limit(1000))
        return _Plan(_source_bare(), ops^)
    if name == "literal_every_field":
        ops.append(
            MorselOp.filter(
                Expr.binary(
                    BIN_NE,
                    Expr.col_ref(String("x")),
                    Expr.literal(_naive_scalar_every_field()),
                )
            )
        )
        return _Plan(_source_bare(), ops^)
    if name == "collect_chain":
        _filter_ops(ops)
        ops.append(_project_op())
        ops.append(MorselOp.limit(1000))
        return _Plan(_source_full(), ops^)
    raise Error("pplan_wire versions: no corpus member named `" + name + "`")


def _names() -> List[String]:
    var n = List[String]()
    n.append(String("scan_bare"))
    n.append(String("scan_full"))
    n.append(String("filter"))
    n.append(String("project"))
    n.append(String("limit"))
    n.append(String("literal_every_field"))
    n.append(String("collect_chain"))
    return n^


def _same_bytes(a: List[UInt8], b: List[UInt8]) -> Bool:
    if len(a) != len(b):
        return False
    for i in range(len(a)):
        if a[i] != b[i]:
            return False
    return True


def _decode_error(var data: List[UInt8]) -> String:
    try:
        _ = pplan_from_bytes(data^)
    except e:
        return String(e)
    return String("")


def test_every_version_2_golden_decodes_to_the_naive_corpus_plan() raises:
    var names = _names()
    for i in range(len(names)):
        var old = _read_hex(_V2_DIR + names[i] + ".hex")
        assert_equal(old[4], UInt8(2), names[i] + ": a version 2 fixture")
        var back = pplan_from_bytes(old^)
        var want = _corpus(names[i])
        assert_true(
            pplan_fields_equal(want.pq, want.ops, back.pq_data, back.ops),
            names[i] + ": the version 2 bytes decode to a different plan",
        )


def test_a_version_2_literal_decodes_with_an_empty_zone() raises:
    var back = pplan_from_bytes(
        _read_hex(_V2_DIR + "literal_every_field.hex")
    )
    var lit = back.ops[0].filter_predicate.value().binary_right_ref().literal_value()
    assert_equal(lit.ts_tz, String(""))
    assert_equal(lit.ts_micros, Int64(1700000000000000))


def test_a_decoded_version_2_plan_re_encodes_as_the_version_3_golden() raises:
    var names = _names()
    for i in range(len(names)):
        if names[i] == "literal_every_field":
            # Its version 3 golden carries a zone the version 2 bytes lack.
            continue
        var back = pplan_from_bytes(_read_hex(_V2_DIR + names[i] + ".hex"))
        var again = pplan_to_bytes(back.pq_data, back.ops)
        assert_true(
            _same_bytes(again, _read_hex(_V3_DIR + names[i] + ".hex")),
            names[i] + ": re-encoded version 2 plan is not the version 3 golden",
        )


def test_the_writer_writes_version_3() raises:
    assert_equal(PPLAN_WIRE_FORMAT_VERSION, UInt32(3))
    assert_equal(PPLAN_WIRE_OLDEST_READ_VERSION, UInt32(2))
    var plan = _corpus(String("scan_full"))
    var bytes = pplan_to_bytes(plan.pq, plan.ops)
    assert_equal(bytes[4], UInt8(3))
    assert_equal(bytes[5], UInt8(0))
    assert_equal(bytes[6], UInt8(0))
    assert_equal(bytes[7], UInt8(0))


def test_every_version_3_golden_carries_version_3_in_its_header() raises:
    """The previous release's reader accepted only version 2 and refused any
    other version with `PPLAN_WIRE_BAD_VERSION: <n>` before reading the body.
    Every version 3 golden carries version byte 3 (little-endian u32 at byte
    4), so that reader refuses it by name rather than misreading the added
    zone strings."""
    var names = _names()
    for i in range(len(names)):
        var bytes = _read_hex(_V3_DIR + names[i] + ".hex")
        assert_equal(bytes[4], UInt8(3), names[i])
        assert_equal(bytes[5], UInt8(0), names[i])
        assert_equal(bytes[6], UInt8(0), names[i])
        assert_equal(bytes[7], UInt8(0), names[i])


def test_versions_outside_2_and_3_are_refused_before_the_body() raises:
    var base = _read_hex(_V3_DIR + "scan_full.hex")
    var bad = List[UInt8]()
    bad.append(UInt8(0))
    bad.append(UInt8(1))
    bad.append(UInt8(4))
    bad.append(UInt8(255))
    for i in range(len(bad)):
        var bytes = base.copy()
        bytes[4] = bad[i]
        assert_equal(
            _decode_error(bytes^),
            String("PPLAN_WIRE_BAD_VERSION: ") + String(Int(bad[i])),
        )
    assert_equal(PPLAN_WIRE_BAD_VERSION, String("PPLAN_WIRE_BAD_VERSION"))


def test_a_zone_convert_is_refused_by_name_on_encode() raises:
    var ops = Slab[MorselOp]()
    ops.append(
        MorselOp.filter(
            Expr.binary(
                BIN_GT,
                Expr.zone_convert(Expr.col_ref(String("t")), String("UTC"), String("")),
                Expr.literal(ScalarValue.timestamp_micros_tz(Int64(1), String("UTC"))),
            )
        )
    )
    var failure = String("")
    try:
        _ = pplan_to_bytes(_source_bare(), ops)
    except e:
        failure = String(e)
    assert_equal(failure, PPLAN_WIRE_UNSUPPORTED_EXPR_TAG + ": tag " + String(Int(EXPR_ZONE_CONVERT)))


def _filter_on(var v: ScalarValue) -> Slab[MorselOp]:
    var ops = Slab[MorselOp]()
    ops.append(
        MorselOp.filter(Expr.binary(BIN_GT, Expr.col_ref(String("t")), Expr.literal(v^)))
    )
    return ops^


def test_a_zone_on_a_scalar_that_is_not_a_timestamp_is_refused_on_encode() raises:
    var v = ScalarValue.from_int64(Int64(5))
    v.ts_tz = String("UTC")
    var failure = String("")
    try:
        _ = pplan_to_bytes(_source_bare(), _filter_on(v^))
    except e:
        failure = String(e)
    assert_equal(failure, PPLAN_WIRE_BAD_ENUM + ": zone on a scalar of kind 0")


def test_a_zone_on_a_scalar_that_is_not_a_timestamp_is_refused_on_decode() raises:
    """A zoned timestamp literal is written, then its kind byte is changed to
    DATE32: the decoder refuses the zone by the kind it sits on. The kind byte
    is 94 bytes before the `ts_tz` length (kind 1, seven i64, a u32, three
    i64, a u8, two i64)."""
    var bytes = pplan_to_bytes(
        _source_bare(),
        _filter_on(ScalarValue.timestamp_micros_tz(Int64(7), String("UTC"))),
    )
    var tail = List[UInt8]()
    tail.append(UInt8(3))
    for _ in range(7):
        tail.append(UInt8(0))
    tail.append(UInt8(ord("U")))
    tail.append(UInt8(ord("T")))
    tail.append(UInt8(ord("C")))
    var at = -1
    for i in range(len(bytes) - len(tail) + 1):
        var hit = True
        for j in range(len(tail)):
            if bytes[i + j] != tail[j]:
                hit = False
                break
        if hit:
            at = i
    assert_true(at >= 94, "the literal's ts_tz is in the encoding")
    assert_equal(bytes[at - 94], SCALAR_KIND_TIMESTAMP, "the kind byte")
    assert_equal(_decode_error(bytes.copy()), "", "the zoned literal decodes")
    bytes[at - 94] = SCALAR_KIND_DATE32
    assert_equal(
        _decode_error(bytes^),
        PPLAN_WIRE_BAD_ENUM + ": zone on a scalar of kind 2",
    )


def main() raises:
    test_every_version_2_golden_decodes_to_the_naive_corpus_plan()
    test_a_version_2_literal_decodes_with_an_empty_zone()
    test_a_decoded_version_2_plan_re_encodes_as_the_version_3_golden()
    test_the_writer_writes_version_3()
    test_every_version_3_golden_carries_version_3_in_its_header()
    test_versions_outside_2_and_3_are_refused_before_the_body()
    test_a_zone_convert_is_refused_by_name_on_encode()
    test_a_zone_on_a_scalar_that_is_not_a_timestamp_is_refused_on_encode()
    test_a_zone_on_a_scalar_that_is_not_a_timestamp_is_refused_on_decode()
    print("ok")
