# =============================================================================
# WireWriteTarget.csv: the CSV options of a write on the wire
# =============================================================================
#
# The plan is a scan of `sales.parquet` (id, amount, year, month); nothing is
# read or written, only encoded and decoded. Bytes the encoder refuses to write
# (an understated version, options a COPY cannot give) are built by hand from
# the field numbers in plan.proto: `WireWriteTarget.csv` is field 6, and
# `WireCsvWriteOptions` holds delimiter 1, quote 2, escape 3, null_text 4,
# header 5, date_format 6 and timestamp_format 7, each left out for DuckDB's
# default.
#
# What each test proves:
#   * test_csv_options_round_trip: a target with every option changed (`;`,
#     `'`, `\`, `NA`, no header, both formats), with no quote and no escape,
#     and with one option only, decodes to the same dialect, field by field,
#     beside the same path, format, codec and plan. Catches an option dropped
#     or read into another field on either side.
#   * test_the_default_dialect_leaves_the_bytes_alone: a CSV target in DuckDB's
#     defaults encodes to the bytes of a target built with no dialect, at
#     version 5, so a reader of the earlier versions keeps reading every
#     default CSV write. Catches the field written when nothing differs.
#   * test_the_version_follows_the_options: a write with CSV options declares
#     9, also with partition columns (which alone declare 7) and over a scan
#     with a credential name (which alone declares 6). Catches an understated
#     envelope an older reader would run in the default dialect.
#   * test_a_reader_of_versions_4_to_8_refuses_csv_options: a reader that
#     speaks only {4, 5, 6, 7, 8} refuses the version-9 envelope by name before
#     it parses the plan, and still admits the default CSV write of the same
#     plan.
#   * test_a_version_5_envelope_without_the_field_is_the_default_dialect:
#     hand-built version-5 bytes with a target of fields 1 to 3, the shape
#     every earlier producer wrote, decode to DuckDB's default dialect.
#   * test_csv_options_under_versions_5_to_8_are_refused: field 6 under
#     versions 5, 6, 7 and 8 is PLAN_WIRE_WRITE_TARGET_VERSION_UNDERSTATED with
#     its whole message, and version 9 with the same target is admitted.
#   * test_a_bad_delimiter_quote_or_escape_is_refused_by_name: an empty
#     delimiter, one of two bytes, a two-byte quote and a two-byte escape are
#     PLAN_WIRE_CSV_OPTIONS_INVALID naming the field; a quote equal to the
#     delimiter, an escape equal to it, and a NULL text holding the delimiter,
#     the quote or the escape are PLAN_WIRE_CSV_OPTIONS_INVALID with DuckDB's
#     reason, on decode and, for a dialect built by hand, on encode. Catches a
#     dialect the writer would write unreadably reaching it.
#   * test_csv_options_are_for_a_csv_file_only: field 6 on a Parquet or a JSON
#     target, even empty, and options given to a Parquet target on encode,
#     are PLAN_WIRE_UNSUPPORTED_WRITE_TARGET with the whole message. Catches
#     options a writer that ignores them would drop silently.
#   * test_plan_from_bytes_names_the_options_it_refuses: the decoder that
#     cannot carry a destination refuses a write with CSV options by
#     PLAN_WIRE_WRITE_TARGET_DROPPED, naming the options.

from std.testing import TestSuite, assert_equal, assert_false, assert_true

from arrow.arrow_types import ArrowType
from arrow.csv_write_dialect import CsvWriteDialect
from arrow.schema import Field, Schema, SchemaBuilder
from arrow.write_target import (
    WCOMP_GZIP,
    WCOMP_SNAPPY,
    WCOMP_UNCOMPRESSED,
    WFMT_CSV,
    WFMT_PARQUET,
    WriteTarget,
)
from plan_ir.logical_plan import LogicalPlan
from scan_source.parquet_source import ParquetSource
from scan_source.pushdown_gate import PushdownGate
from scan_source.scan_binding import ScanBinding, scan_kind_id
from scan_source.scan_params import ScanParams
from scan_source.source_variant import SourceVariant, SOURCE_VARIANT_BINDING
from plan_wire import (
    PLAN_WIRE_ACCESS_MIN_VERSION,
    PLAN_WIRE_CSV_OPTIONS_INVALID,
    PLAN_WIRE_CSV_OPTIONS_MIN_VERSION,
    PLAN_WIRE_DATABASE_WRITE_MIN_VERSION,
    PLAN_WIRE_FORMAT_VERSION,
    PLAN_WIRE_PARTITIONED_WRITE_MIN_VERSION,
    PLAN_WIRE_UNSUPPORTED_WRITE_TARGET,
    PLAN_WIRE_VERSION_MISMATCH,
    PLAN_WIRE_WRITE_TARGET_DROPPED,
    PLAN_WIRE_WRITE_TARGET_MIN_VERSION,
    PLAN_WIRE_WRITE_TARGET_VERSION_UNDERSTATED,
    PlanWireVersionSet,
    plan_envelope_from_bytes,
    plan_from_bytes,
    plan_to_bytes,
    plan_to_bytes_with_write_target,
    plan_wire_admit,
    plan_wire_envelope_prescan,
)
from plan_proto.plan import WirePlan, WirePlanEnvelope
from proto_codec import decode_proto, encode_proto


def _schema() -> Schema:
    var sb = SchemaBuilder()
    sb.add_field(Field("id", ArrowType.INT64, False))
    sb.add_field(Field("amount", ArrowType.INT64, True))
    sb.add_field(Field("year", ArrowType.INT64, False))
    sb.add_field(Field("month", ArrowType.INT64, False))
    return sb.build()


def _plan() raises -> LogicalPlan:
    return LogicalPlan.scan_from_source(
        SourceVariant(ParquetSource("sales.parquet", _schema())), _schema()
    )


def _credentialed_plan(credential: String) raises -> LogicalPlan:
    """A database scan of the same four columns whose binding carries the
    name of a credential: alone, such a plan declares version 6."""
    var params = ScanParams()
    params.put_str(String("host"), String("db.example.test"))
    var binding = ScanBinding(
        kind_id=scan_kind_id(String("komira.postgres.table")),
        kind_name=String("komira.postgres.table"),
        name=String("postgres://db.example.test:5432/app table=public.sales"),
        params=params^,
        schema=_schema(),
        fingerprint=UInt64(0x5A1E),
        structural_id=UInt64(0x5A1E),
        gate=PushdownGate.reject_all(),
        credential=credential.copy(),
    )
    return LogicalPlan.scan_from_source(
        SourceVariant(tag=SOURCE_VARIANT_BINDING, binding=binding^), _schema()
    )


def _every_option() -> CsvWriteDialect:
    """Every field changed from DuckDB's default."""
    var d = CsvWriteDialect()
    d.delimiter = 0x3B  # ;
    d.quote = Optional[UInt8](0x27)  # '
    d.escape = Optional[UInt8](0x5C)  # \
    d.null_text = String("NA")
    d.header = False
    d.date_format = Optional[String](String("%d/%m/%Y"))
    d.timestamp_format = Optional[String](String("%d/%m/%Y %H:%M:%S.%f"))
    return d^


def _csv(var d: CsvWriteDialect) -> WriteTarget:
    return WriteTarget("out.csv", WFMT_CSV, WCOMP_UNCOMPRESSED, List[String](), d^)


def _opt_byte(v: Optional[UInt8]) -> String:
    """An optional byte as text, for one assertion."""
    if not v:
        return String("none")
    return String(Int(v.value()))


def _opt_str(v: Optional[String]) -> String:
    if not v:
        return String("none")
    return String("'") + v.value() + "'"


def _dialect(d: CsvWriteDialect) -> String:
    """Every field of `d`, in one line."""
    return (
        String(Int(d.delimiter)) + " " + _opt_byte(d.quote) + " "
        + _opt_byte(d.escape) + " '" + d.null_text + "' "
        + String(d.header) + " " + _opt_str(d.date_format) + " "
        + _opt_str(d.timestamp_format)
    )


# ---- hand-built bytes, from plan.proto's field numbers ----------------------


def _varint(mut out: List[UInt8], var v: UInt64):
    while v >= 0x80:
        out.append(UInt8(v & 0x7F) | 0x80)
        v >>= 7
    out.append(UInt8(v))


def _len_field(mut out: List[UInt8], field: Int, payload: List[UInt8]):
    _varint(out, UInt64(field << 3 | 2))
    _varint(out, UInt64(len(payload)))
    out.extend(payload.copy())


def _str_field(mut out: List[UInt8], field: Int, s: String):
    var payload = List[UInt8]()
    for b in s.as_bytes():
        payload.append(b)
    _len_field(out, field, payload)


def _varint_field(mut out: List[UInt8], field: Int, v: UInt64):
    _varint(out, UInt64(field << 3))
    _varint(out, v)


def _wire_target(
    fmt_wire: UInt64, codec_wire: UInt64, csv: Optional[List[UInt8]]
) -> List[UInt8]:
    """`WireWriteTarget`: path 1 (`out.csv`), format 2, codec 3 (wire numbers
    are engine codes + 1), and `csv`, when given, as field 6."""
    var out = List[UInt8]()
    _str_field(out, 1, "out.csv")
    _varint_field(out, 2, fmt_wire)
    _varint_field(out, 3, codec_wire)
    if csv:
        _len_field(out, 6, csv.value())
    return out^


def _options(
    delimiter: Optional[String] = None,
    quote: Optional[String] = None,
    escape: Optional[String] = None,
    null_text: Optional[String] = None,
) -> List[UInt8]:
    """`WireCsvWriteOptions` with the given string fields set."""
    var out = List[UInt8]()
    if delimiter:
        _str_field(out, 1, delimiter.value())
    if quote:
        _str_field(out, 2, quote.value())
    if escape:
        _str_field(out, 3, escape.value())
    if null_text:
        _str_field(out, 4, null_text.value())
    return out^


def _no_header() -> List[UInt8]:
    """`WireCsvWriteOptions` with `header` (field 5) set to false."""
    var out = List[UInt8]()
    _varint_field(out, 5, 0)
    return out^


def _envelope(version: UInt32, target: List[UInt8]) raises -> List[UInt8]:
    """`WirePlanEnvelope`: format_version 1, the plan 2, the target 3."""
    var plain = decode_proto[WirePlanEnvelope](plan_to_bytes(_plan()))
    var out = List[UInt8]()
    _varint_field(out, 1, UInt64(version))
    _len_field(out, 2, encode_proto[WirePlan](plain.plan.value()))
    _len_field(out, 3, target)
    return out^


def _decode_error(var bytes: List[UInt8]) -> String:
    try:
        _ = plan_envelope_from_bytes(bytes^)
    except e:
        return String(e)
    return String("decoded")


def _encode_error(target: WriteTarget) -> String:
    try:
        _ = plan_to_bytes_with_write_target(_plan(), target)
    except e:
        return String(e)
    return String("encoded")


def _version(bytes: List[UInt8]) raises -> Int:
    return Int(plan_wire_envelope_prescan(bytes).version)


# ---- the tests -----------------------------------------------------------------


def test_csv_options_round_trip() raises:
    var back = plan_envelope_from_bytes(
        plan_to_bytes_with_write_target(_plan(), _csv(_every_option()))
    )
    ref t = back.write_target.value()
    assert_equal(t.path, "out.csv")
    assert_equal(Int(t.fmt), Int(WFMT_CSV))
    assert_equal(Int(t.codec), Int(WCOMP_UNCOMPRESSED))
    assert_equal(_dialect(t.csv), _dialect(_every_option()))
    assert_equal(_dialect(t.csv), "59 39 92 'NA' False '%d/%m/%Y' '%d/%m/%Y %H:%M:%S.%f'")
    assert_equal(back.take_plan().structural_hash(), _plan().structural_hash())

    var bare = CsvWriteDialect()
    bare.quote = Optional[UInt8]()
    bare.escape = Optional[UInt8]()
    var none = plan_envelope_from_bytes(plan_to_bytes_with_write_target(_plan(), _csv(bare.copy())))
    assert_equal(_dialect(none.write_target.value().csv), "44 none none '' True none none")

    var tab = CsvWriteDialect()
    tab.delimiter = 0x09
    var one = plan_envelope_from_bytes(plan_to_bytes_with_write_target(_plan(), _csv(tab.copy())))
    assert_equal(_dialect(one.write_target.value().csv), "9 34 34 '' True none none")


def test_the_default_dialect_leaves_the_bytes_alone() raises:
    var plain = plan_to_bytes_with_write_target(
        _plan(), WriteTarget("out.csv", WFMT_CSV, WCOMP_UNCOMPRESSED)
    )
    var defaults = plan_to_bytes_with_write_target(_plan(), _csv(CsvWriteDialect()))
    assert_true(plain == defaults, "the default dialect changed the bytes")
    assert_equal(_version(defaults), Int(PLAN_WIRE_WRITE_TARGET_MIN_VERSION))
    var back = plan_envelope_from_bytes(defaults^)
    assert_true(back.write_target.value().csv.is_default())


def test_the_version_follows_the_options() raises:
    var no_header = CsvWriteDialect()
    no_header.header = False
    assert_equal(
        _version(plan_to_bytes_with_write_target(_plan(), _csv(no_header.copy()))),
        Int(PLAN_WIRE_CSV_OPTIONS_MIN_VERSION),
    )
    assert_equal(Int(PLAN_WIRE_CSV_OPTIONS_MIN_VERSION), 9)
    var tree = WriteTarget("out", WFMT_CSV, WCOMP_GZIP, [String("year")], no_header.copy())
    assert_equal(
        _version(plan_to_bytes_with_write_target(_plan(), tree)),
        Int(PLAN_WIRE_CSV_OPTIONS_MIN_VERSION),
    )
    var credential = String("uri.0123456789abcdef")
    var bytes = plan_to_bytes_with_write_target(
        _credentialed_plan(credential), _csv(no_header.copy())
    )
    assert_equal(_version(bytes), Int(PLAN_WIRE_CSV_OPTIONS_MIN_VERSION))
    var back = plan_envelope_from_bytes(bytes^)
    assert_false(back.write_target.value().csv.header)
    var plan = back.take_plan()
    assert_equal(
        String(plan.scan_data_ref().source.binding_ref().credential), credential
    )


def test_a_reader_of_versions_4_to_8_refuses_csv_options() raises:
    var earlier = (
        PlanWireVersionSet.only(PLAN_WIRE_FORMAT_VERSION)
        .plus(PLAN_WIRE_WRITE_TARGET_MIN_VERSION)
        .plus(PLAN_WIRE_ACCESS_MIN_VERSION)
        .plus(PLAN_WIRE_PARTITIONED_WRITE_MIN_VERSION)
        .plus(PLAN_WIRE_DATABASE_WRITE_MIN_VERSION)
    )
    var refusal = String("")
    try:
        plan_wire_admit(
            plan_to_bytes_with_write_target(_plan(), _csv(_every_option())), earlier
        )
    except e:
        refusal = String(e)
    assert_true(
        refusal.startswith(
            PLAN_WIRE_VERSION_MISMATCH + ": these bytes declare format_version=9;"
        ),
        "a {4, 5, 6, 7, 8} reader did not refuse version 9 by name: " + refusal,
    )
    plan_wire_admit(
        plan_to_bytes_with_write_target(_plan(), _csv(CsvWriteDialect())), earlier
    )


def test_a_version_5_envelope_without_the_field_is_the_default_dialect() raises:
    # csv = 1 + 1, uncompressed = 1 + 1.
    var old = _envelope(5, _wire_target(2, 2, None))
    var back = plan_envelope_from_bytes(old^)
    ref t = back.write_target.value()
    assert_equal(t.path, "out.csv")
    assert_equal(Int(t.fmt), Int(WFMT_CSV))
    assert_equal(_dialect(t.csv), _dialect(CsvWriteDialect()))


def test_csv_options_under_versions_5_to_8_are_refused() raises:
    var target = _wire_target(2, 2, Optional(_no_header()))
    for v in range(5, 9):
        assert_equal(
            _decode_error(_envelope(UInt32(v), target)),
            String(PLAN_WIRE_WRITE_TARGET_VERSION_UNDERSTATED)
            + ": these bytes carry `WireWriteTarget.csv` (field 6) and declare"
            " format_version="
            + String(v)
            + ", but a write with CSV options MUST declare at least 9: a reader"
            " of an earlier version skips the field and writes the file in"
            " DuckDB's default CSV dialect. Set format_version=9 on the"
            " envelope.",
        )
    var back = plan_envelope_from_bytes(_envelope(9, target))
    assert_false(back.write_target.value().csv.header)


def test_a_bad_delimiter_quote_or_escape_is_refused_by_name() raises:
    assert_equal(
        _decode_error(_envelope(9, _wire_target(2, 2, Optional(_options(delimiter=String("")))))),
        String(PLAN_WIRE_CSV_OPTIONS_INVALID)
        + ": `WireCsvWriteOptions.delimiter` (field 1) is 0 bytes; the"
        " delimiter is exactly one byte",
    )
    assert_equal(
        _decode_error(_envelope(9, _wire_target(2, 2, Optional(_options(delimiter=String("||")))))),
        String(PLAN_WIRE_CSV_OPTIONS_INVALID)
        + ": `WireCsvWriteOptions.delimiter` (field 1) is 2 bytes; the"
        " delimiter is exactly one byte",
    )
    assert_equal(
        _decode_error(_envelope(9, _wire_target(2, 2, Optional(_options(quote=String("''")))))),
        String(PLAN_WIRE_CSV_OPTIONS_INVALID)
        + ": `WireCsvWriteOptions.quote` (field 2) is 2 bytes; it is one byte,"
        " or empty for none",
    )
    assert_equal(
        _decode_error(_envelope(9, _wire_target(2, 2, Optional(_options(escape=String("\\\\")))))),
        String(PLAN_WIRE_CSV_OPTIONS_INVALID)
        + ": `WireCsvWriteOptions.escape` (field 3) is 2 bytes; it is one"
        " byte, or empty for none",
    )
    assert_equal(
        _decode_error(
            _envelope(9, _wire_target(2, 2, Optional(_options(delimiter=String("|"), quote=String("|")))))
        ),
        String(PLAN_WIRE_CSV_OPTIONS_INVALID)
        + ": CSV_DIALECT_INVALID: COPY ... (DELIMITER '|'): QUOTE must not"
        " appear in the DELIMITER specification and vice versa",
    )
    assert_equal(
        _decode_error(
            _envelope(9, _wire_target(2, 2, Optional(_options(delimiter=String(";"), escape=String(";")))))
        ),
        String(PLAN_WIRE_CSV_OPTIONS_INVALID)
        + ": CSV_DIALECT_INVALID: COPY ... (DELIMITER ';'): ESCAPE must not"
        " appear in the DELIMITER specification and vice versa",
    )
    assert_equal(
        _decode_error(
            _envelope(9, _wire_target(2, 2, Optional(_options(delimiter=String(";"), null_text=String("N;A")))))
        ),
        String(PLAN_WIRE_CSV_OPTIONS_INVALID)
        + ": CSV_DIALECT_INVALID: COPY ... (NULL 'N;A'): DELIMITER must not"
        " appear in the NULL specification and vice versa",
    )
    assert_equal(
        _decode_error(_envelope(9, _wire_target(2, 2, Optional(_options(null_text=String("\"NA\"")))))),
        String(PLAN_WIRE_CSV_OPTIONS_INVALID)
        + ": CSV_DIALECT_INVALID: COPY ... (NULL '\"NA\"'): QUOTE must not"
        " appear in the NULL specification and vice versa",
    )
    assert_equal(
        _decode_error(
            _envelope(9, _wire_target(2, 2, Optional(_options(quote=String("'"), escape=String("\\"), null_text=String("N\\A")))))
        ),
        String(PLAN_WIRE_CSV_OPTIONS_INVALID)
        + ": CSV_DIALECT_INVALID: COPY ... (NULL 'N\\A'): ESCAPE must not"
        " appear in the NULL specification and vice versa",
    )
    # A dialect no COPY can spell, built by hand, is refused before it is
    # written.
    var clash = CsvWriteDialect()
    clash.delimiter = 0x22
    assert_equal(
        _encode_error(_csv(clash^)),
        String(PLAN_WIRE_CSV_OPTIONS_INVALID)
        + ": CSV_DIALECT_INVALID: COPY ... (DELIMITER '\"'): QUOTE must not"
        " appear in the DELIMITER specification and vice versa",
    )
    # A byte that is not ASCII would reach the wire as two bytes of UTF-8.
    var wide = CsvWriteDialect()
    wide.delimiter = 0xE9
    assert_equal(
        _encode_error(_csv(wide^)),
        String(PLAN_WIRE_CSV_OPTIONS_INVALID)
        + ": the delimiter byte 0xe9 is not ASCII; the wire carries a"
        " delimiter, a quote and an escape as one ASCII character",
    )
    var wide_quote = CsvWriteDialect()
    wide_quote.quote = Optional[UInt8](0x80)
    assert_equal(
        _encode_error(_csv(wide_quote^)),
        String(PLAN_WIRE_CSV_OPTIONS_INVALID)
        + ": the quote byte 0x80 is not ASCII; the wire carries a"
        " delimiter, a quote and an escape as one ASCII character",
    )
    var wide_escape = CsvWriteDialect()
    wide_escape.escape = Optional[UInt8](0xFF)
    assert_equal(
        _encode_error(_csv(wide_escape^)),
        String(PLAN_WIRE_CSV_OPTIONS_INVALID)
        + ": the escape byte 0xff is not ASCII; the wire carries a"
        " delimiter, a quote and an escape as one ASCII character",
    )
    # The same fields with valid values decode.
    var ok = plan_envelope_from_bytes(
        _envelope(9, _wire_target(2, 2, Optional(_options(delimiter=String("|"), quote=String(""), escape=String(""), null_text=String("NA")))))
    )
    assert_equal(_dialect(ok.write_target.value().csv), "124 none none 'NA' True none none")


def test_csv_options_are_for_a_csv_file_only() raises:
    # parquet = 0 + 1, snappy = 0 + 1; json = 2 + 1.
    assert_equal(
        _decode_error(_envelope(9, _wire_target(1, 1, Optional(_no_header())))),
        String(PLAN_WIRE_UNSUPPORTED_WRITE_TARGET)
        + ": 'out.csv' (FORMAT 'parquet', COMPRESSION 'snappy', HEADER false):"
        " CSV options are written for FORMAT 'csv', not 'parquet'",
    )
    assert_equal(
        _decode_error(_envelope(9, _wire_target(1, 1, Optional(List[UInt8]())))),
        String(PLAN_WIRE_UNSUPPORTED_WRITE_TARGET)
        + ": 'out.csv' (FORMAT 'parquet', COMPRESSION 'snappy'): CSV options"
        " are written for FORMAT 'csv', not 'parquet'",
    )
    assert_equal(
        _decode_error(_envelope(9, _wire_target(3, 2, Optional(_options(delimiter=String(";")))))),
        String(PLAN_WIRE_UNSUPPORTED_WRITE_TARGET)
        + ": 'out.csv' (FORMAT 'json', COMPRESSION 'uncompressed', DELIMITER"
        " ';'): CSV options are written for FORMAT 'csv', not 'json'",
    )
    var no_header = CsvWriteDialect()
    no_header.header = False
    assert_equal(
        _encode_error(
            WriteTarget("out.parquet", WFMT_PARQUET, WCOMP_SNAPPY, List[String](), no_header^)
        ),
        String(PLAN_WIRE_UNSUPPORTED_WRITE_TARGET)
        + ": 'out.parquet' (FORMAT 'parquet', COMPRESSION 'snappy', HEADER"
        " false): CSV options are written for FORMAT 'csv', not 'parquet'",
    )


def test_plan_from_bytes_names_the_options_it_refuses() raises:
    var refusal = String("")
    try:
        _ = plan_from_bytes(
            plan_to_bytes_with_write_target(_plan(), _csv(_every_option()))
        )
    except e:
        refusal = String(e)
    assert_true(
        refusal.startswith(
            PLAN_WIRE_WRITE_TARGET_DROPPED
            + ": these bytes carry a write target ('out.csv' (FORMAT 'csv',"
            " COMPRESSION 'uncompressed', DELIMITER ';', QUOTE '''', ESCAPE"
            " '\\', NULL 'NA', HEADER false, DATEFORMAT '%d/%m/%Y',"
            " TIMESTAMPFORMAT '%d/%m/%Y %H:%M:%S.%f'))"
        ),
        refusal,
    )


def main() raises:
    TestSuite.discover_tests[__functions_in_module()]().run()
