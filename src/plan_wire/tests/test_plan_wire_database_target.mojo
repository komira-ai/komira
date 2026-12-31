# =============================================================================
# test_plan_wire_database_target.mojo — THE DATABASE ARM OF `WireWriteTarget`.
# =============================================================================
#
# `WireWriteTarget.destination` carries a file (`path = 1`) or a table of a
# database (`database = 14`). This file holds what the second arm promises:
#
#   VERSION   An envelope whose target is the database arm declares 8. The
#             previous release's reader (`{4, 5, 6, 7}`) refuses it by version, this
#             release reads the previous release's envelopes unchanged, and a
#             file target still declares 5.
#   ROUND TRIP Every field of the SQLite arm survives encode and decode, for
#             every write mode.
#   REFUSALS  Each decode refusal is a whole message that starts with its own
#             token, and the encoder runs the same checks. Bytes are built by
#             hand from the protobuf framing, because the encoder cannot write
#             the envelopes most of these legs need.
#   DROPPED   `plan_from_bytes` refuses a database envelope by name and says
#             which table, rather than returning a plan that writes nothing.
#
# Every message is compared by exact equality.
# =============================================================================

from std.testing import TestSuite, assert_equal, assert_false, assert_true

from arrow.arrow_types import ArrowType
from arrow.schema import Field, Schema, SchemaBuilder
from arrow.write_target import WFMT_PARQUET, WCOMP_UNCOMPRESSED, WriteTarget
from plan_ir.logical_plan import LogicalPlan
from plan_proto.plan import WirePlanEnvelope
from proto_codec import decode_proto
from scan_source.pushdown_gate import PushdownGate
from scan_source.scan_binding import (
    ScanBinding,
    scan_kind_id,
    SNAPSHOT_PINNED,
)
from scan_source.scan_params import ScanParams
from scan_source.source_variant import SourceVariant, SOURCE_VARIANT_ORC

from plan_wire import (
    DATABASE_WRITE_APPEND_OR_CREATE,
    DATABASE_WRITE_CREATE,
    DATABASE_WRITE_DELETE_ROWS_OR_CREATE,
    DATABASE_WRITE_REPLACE,
    DatabaseTableTarget,
    PLAN_WIRE_ACCESS_MIN_VERSION,
    PLAN_WIRE_PARTITIONED_WRITE_MIN_VERSION,
    PLAN_WIRE_DATABASE_FIELD_NOT_ALLOWED,
    PLAN_WIRE_DATABASE_FORMAT_NOT_ALLOWED,
    PLAN_WIRE_DATABASE_KIND_UNSPECIFIED,
    PLAN_WIRE_DATABASE_KIND_UNSUPPORTED,
    PLAN_WIRE_DATABASE_MODE_INVALID,
    PLAN_WIRE_DATABASE_PATH_EMPTY,
    PLAN_WIRE_DATABASE_PATH_RELATIVE,
    PLAN_WIRE_DATABASE_TABLE_EMPTY,
    PLAN_WIRE_DATABASE_WRITE_MIN_VERSION,
    PLAN_WIRE_FORMAT_VERSION,
    PLAN_WIRE_UNSUPPORTED_WRITE_TARGET,
    PLAN_WIRE_WRITE_TARGET_DROPPED,
    PLAN_WIRE_WRITE_TARGET_MIN_VERSION,
    PLAN_WIRE_WRITE_TARGET_VERSION_UNDERSTATED,
    PlanWireVersionSet,
    plan_envelope_from_bytes,
    plan_from_bytes,
    plan_to_bytes,
    plan_to_bytes_with_database_target,
    plan_to_bytes_with_write_target,
    plan_wire_admit,
    plan_wire_supported_versions,
)


# ---- the framing, from the protobuf spec (not the codec's encoder) ------------


def _varint(v: UInt64) -> List[UInt8]:
    var out = List[UInt8]()
    var x = v
    while True:
        var group = UInt8(x & 0x7F)
        x >>= 7
        if x != 0:
            out.append(group | 0x80)
        else:
            out.append(group)
            break
    return out^


def _tag(field_no: Int, wire: Int) -> List[UInt8]:
    return _varint(UInt64((field_no << 3) | wire))


def _len_field(field_no: Int, var payload: List[UInt8]) -> List[UInt8]:
    var out = _tag(field_no, 2)
    out.extend(_varint(UInt64(len(payload))))
    out.extend(payload^)
    return out^


def _varint_field(field_no: Int, v: UInt64) -> List[UInt8]:
    var out = _tag(field_no, 0)
    out.extend(_varint(v))
    return out^


def _string_field(field_no: Int, s: String) -> List[UInt8]:
    var body = List[UInt8]()
    for b in s.as_bytes():
        body.append(b)
    return _len_field(field_no, body^)


# ---- a plan to carry ------------------------------------------------------------


def _schema() raises -> Schema:
    var sb = SchemaBuilder()
    sb.add_field(Field("a", ArrowType.INT64, False))
    sb.add_field(Field("s", ArrowType.STRING, True))
    return sb.build()


def _plan() raises -> LogicalPlan:
    var p = ScanParams()
    p.put_str(String("path"), String("/data/orders.orc"))
    return LogicalPlan.scan_from_source(
        SourceVariant(
            tag=SOURCE_VARIANT_ORC,
            binding=ScanBinding(
                kind_id=scan_kind_id(String("komira.orc")),
                kind_name=String("komira.orc"),
                name=String("orders"),
                params=p^,
                schema=_schema(),
                fingerprint=UInt64(0xDEADBEEF),
                structural_id=UInt64(0xFEEDFACE),
                gate=PushdownGate.conjunctive_comparison(),
                snapshot_policy=SNAPSHOT_PINNED,
                snapshot_token=UInt64(1234567890),
            ),
        ),
        _schema(),
    )


def _plan_field() raises -> List[UInt8]:
    """The bytes of `WirePlanEnvelope.plan` (field 2) as this build writes a
    plain plan: the plain envelope with its two-byte version field cut off."""
    var plain = plan_to_bytes(_plan())
    assert_true(
        len(plain) > 2 and plain[0] == UInt8(0x08) and plain[1] == UInt8(4),
        "a plain envelope no longer starts with the version-4 varint",
    )
    var out = List[UInt8]()
    for i in range(2, len(plain)):
        out.append(plain[i])
    return out^


def _envelope(version: UInt64, var target: List[UInt8]) raises -> List[UInt8]:
    """A write envelope built by hand: version, the plan, field 3."""
    var out = _varint_field(1, version)
    out.extend(_plan_field())
    out.extend(_len_field(3, target^))
    return out^


def _database_record(
    kind: UInt64,
    path: String,
    table: String,
    mode: UInt64,
) -> List[UInt8]:
    """`WireDatabaseTable` with the fields every case sets; each refusal case
    appends the one field it breaks."""
    var out = _varint_field(1, kind)
    if path.byte_length() != 0:
        out.extend(_string_field(2, path))
    if table.byte_length() != 0:
        out.extend(_string_field(8, table))
    if mode != 0:
        out.extend(_varint_field(9, mode))
    return out^


def _sqlite_record() -> List[UInt8]:
    return _database_record(1, String("/data/app.db"), String("orders"), 3)


def _database_envelope(var record: List[UInt8]) raises -> List[UInt8]:
    """A version-8 envelope whose target is the database arm (field 14)."""
    return _envelope(UInt64(8), _len_field(14, record^))


def _refusal_of(bytes: List[UInt8]) raises -> String:
    """The message `plan_envelope_from_bytes` raises for `bytes`; the test fails
    when it does not raise."""
    try:
        _ = plan_envelope_from_bytes(bytes.copy())
    except e:
        return String(e)
    raise Error("the bytes were accepted; a refusal was expected")


def _decodes_sqlite_target(bytes: List[UInt8]) raises -> DatabaseTableTarget:
    var decoded = plan_envelope_from_bytes(bytes.copy())
    assert_false(
        Bool(decoded.write_target),
        "a database arm must not decode as a file target",
    )
    assert_true(Bool(decoded.database_target), "the database arm was lost")
    return decoded.database_target.value().copy()


# ---- the version ----------------------------------------------------------------


def test_plan_wire_database_target_version() raises:
    """The previous release's reader refuses a database envelope by version,
    this release reads that release's envelopes unchanged, and the file target
    keeps version 5 and its records."""
    var previous = (
        PlanWireVersionSet.only(PLAN_WIRE_FORMAT_VERSION)
        .plus(PLAN_WIRE_WRITE_TARGET_MIN_VERSION)
        .plus(PLAN_WIRE_ACCESS_MIN_VERSION)
        .plus(PLAN_WIRE_PARTITIONED_WRITE_MIN_VERSION)
    )
    assert_equal(
        previous.render(),
        "{4, 5, 6, 7}",
        "the previous release reads {4, 5, 6, 7}",
    )
    assert_equal(
        plan_wire_supported_versions().render(),
        "{4, 5, 6, 7, 8, 9}",
        "this release reads {4, 5, 6, 7, 8, 9}",
    )
    assert_equal(Int(PLAN_WIRE_DATABASE_WRITE_MIN_VERSION), 8, "the database version")

    # The previous release's reader meets the database envelope.
    var database = plan_to_bytes_with_database_target(
        _plan(),
        DatabaseTableTarget(
            String("/data/app.db"), String("orders"), DATABASE_WRITE_CREATE
        ),
    )
    var refusal = String("")
    try:
        plan_wire_admit(database, previous)
    except e:
        refusal = String(e)
    assert_true(
        refusal.startswith(
            "PLAN_WIRE_VERSION_MISMATCH: these bytes declare format_version=8;"
            " this build speaks {4, 5, 6, 7}. Refused BEFORE the plan was parsed"
        ),
        "the previous release did not refuse the database envelope by"
        " version, got: " + refusal,
    )
    # This release admits the same bytes.
    plan_wire_admit(database, plan_wire_supported_versions())
    assert_equal(Int(database[1]), 8, "the database arm declares version 8")

    # This release reads the previous release's envelopes: a plain plan at 4
    # and a file target (fields 1 to 3 only) at 5, both built by hand.
    var plain = plan_to_bytes(_plan())
    plan_wire_admit(plain, previous)
    _ = plan_from_bytes(plain.copy())
    var file_record = _string_field(1, String("/data/out.parquet"))
    file_record.extend(_varint_field(2, UInt64(1)))
    file_record.extend(_varint_field(3, UInt64(2)))
    var previous_file = _envelope(UInt64(5), file_record^)
    plan_wire_admit(previous_file, previous)
    var decoded = plan_envelope_from_bytes(previous_file^)
    assert_false(
        Bool(decoded.database_target), "a file target decoded as a database one"
    )
    var target = decoded.write_target.value().copy()
    assert_equal(target.path, "/data/out.parquet", "the file path is unchanged")
    assert_equal(Int(target.fmt), Int(WFMT_PARQUET), "the file format is unchanged")
    assert_equal(
        Int(target.codec), Int(WCOMP_UNCOMPRESSED), "the file codec is unchanged"
    )

    # A file target still declares 5 and writes the same three records; only
    # their order differs from the previous release, because the generated
    # encoder writes a oneof's arms after the plain fields.
    var written = plan_to_bytes_with_write_target(
        _plan(),
        WriteTarget(
            String("/data/out.parquet"), WFMT_PARQUET, WCOMP_UNCOMPRESSED
        ),
    )
    var expected_record = _varint_field(2, UInt64(1))
    expected_record.extend(_varint_field(3, UInt64(2)))
    expected_record.extend(_string_field(1, String("/data/out.parquet")))
    var expected = _envelope(UInt64(5), expected_record^)
    assert_equal(len(written), len(expected), "the file envelope's length")
    for i in range(len(expected)):
        assert_equal(Int(written[i]), Int(expected[i]), "file envelope byte " + String(i))


# ---- the round trip ---------------------------------------------------------------


def test_database_target_round_trips_every_field_of_the_sqlite_arm() raises:
    """Path, table and each of the four modes come back as written, and the
    wire record holds the SQLite kind and nothing a server kind has."""
    var modes = List[Int]()
    modes.append(DATABASE_WRITE_CREATE)
    modes.append(DATABASE_WRITE_REPLACE)
    modes.append(DATABASE_WRITE_APPEND_OR_CREATE)
    modes.append(DATABASE_WRITE_DELETE_ROWS_OR_CREATE)
    for i in range(len(modes)):
        var bytes = plan_to_bytes_with_database_target(
            _plan(),
            DatabaseTableTarget(
                String("/data/app.db"), String("o\"rders; --"), modes[i]
            ),
        )
        var back = _decodes_sqlite_target(bytes)
        assert_equal(back.path, "/data/app.db", "path")
        assert_equal(back.table, "o\"rders; --", "the table name as written")
        assert_equal(back.mode, modes[i], "mode " + String(modes[i]))
        assert_equal(
            back.describe(),
            "sqlite:/data/app.db table=o\"rders; --",
            "the location grammar",
        )

    var env = decode_proto[WirePlanEnvelope](
        plan_to_bytes_with_database_target(
            _plan(),
            DatabaseTableTarget(
                String("/data/app.db"), String("orders"), DATABASE_WRITE_REPLACE
            ),
        )
    )
    assert_equal(Int(env.format_version), 8, "format_version")
    var wt = env.write_target.value().copy()
    assert_equal(wt._oneof0_case, 2, "the database arm is the one set")
    assert_false(Bool(wt.path), "the file arm stays unset")
    assert_equal(wt.format.number(), 0, "format stays unset")
    assert_equal(wt.codec.number(), 0, "codec stays unset")
    ref t = wt.database.value()
    assert_equal(t.kind.number(), 1, "kind is SQLITE")
    assert_equal(t.path, "/data/app.db", "wire path")
    assert_equal(t.host, "", "host stays empty")
    assert_equal(Int(t.port), 0, "port stays 0")
    assert_equal(t.database, "", "database stays empty")
    assert_equal(t.tls.number(), 0, "tls stays unset")
    assert_equal(t.schema, "", "schema stays empty")
    assert_equal(t.table, "orders", "wire table")
    assert_equal(t.mode.number(), 2, "wire mode is REPLACE")


def test_the_later_destination_arm_wins_on_decode() raises:
    """A message that carries both arms is the oneof's: the last one seen is
    the destination, so a file record followed by a database record writes the
    table and no file."""
    var target = _string_field(1, String("/data/out.parquet"))
    target.extend(_len_field(14, _sqlite_record()))
    var back = _decodes_sqlite_target(_envelope(UInt64(8), target^))
    assert_equal(back.table, "orders", "the database arm is the destination")


# ---- the version floor --------------------------------------------------------------


def test_a_database_arm_under_version_five_is_refused_as_understated() raises:
    """Under 4 the prescan refuses any write target; under 5 the floor of the
    database arm is checked on the decoded field. Both are
    `PLAN_WIRE_WRITE_TARGET_VERSION_UNDERSTATED`, and neither runs the plan."""
    var under_four = _envelope(UInt64(4), _len_field(14, _sqlite_record()))
    assert_equal(
        _refusal_of(under_four),
        PLAN_WIRE_WRITE_TARGET_VERSION_UNDERSTATED
        + ": these bytes carry `WirePlanEnvelope.write_target` (field 3) and"
        " declare format_version=4, but a write-carrying envelope MUST declare"
        " at least 5. ⚠ THIS BUILD COULD HAVE EXECUTED THEM CORRECTLY AND"
        " REFUSES ANYWAY, on purpose. The version is what makes a reader that"
        " does NOT know field 3 refuse instead of skipping it — and a reader"
        " that skips it runs the query, returns rows, writes NO FILE and"
        " raises nothing. Understating the version hands those bytes to every"
        " such reader. Set format_version=5 on the envelope.",
        "the database arm under version 4",
    )
    var five = _envelope(UInt64(5), _len_field(14, _sqlite_record()))
    assert_equal(
        _refusal_of(five),
        PLAN_WIRE_WRITE_TARGET_VERSION_UNDERSTATED
        + ": these bytes carry `WireWriteTarget.database` (field 14) and"
        " declare format_version=5, but a database write target MUST declare"
        " at least 8. A reader that does not know field 14 skips it, runs the"
        " query and writes no row. Set format_version=8 on the envelope.",
        "the database arm under version 5",
    )
    # The same record under 8 is accepted.
    _ = _decodes_sqlite_target(_database_envelope(_sqlite_record()))


def test_a_database_arm_under_version_six_is_refused_as_understated() raises:
    """6 is the floor of a scan's access, not of the database arm: a database
    target that declares 6 is refused as understated, and the plan is not run."""
    var six = _envelope(UInt64(6), _len_field(14, _sqlite_record()))
    assert_equal(
        _refusal_of(six),
        PLAN_WIRE_WRITE_TARGET_VERSION_UNDERSTATED
        + ": these bytes carry `WireWriteTarget.database` (field 14) and"
        " declare format_version=6, but a database write target MUST declare"
        " at least 8. A reader that does not know field 14 skips it, runs the"
        " query and writes no row. Set format_version=8 on the envelope.",
        "the database arm under version 6",
    )


def test_a_database_arm_under_version_seven_is_refused_as_understated() raises:
    """7 is the floor of a write with partition columns, not of the database
    arm: a database target that declares 7 is refused as understated, and the
    plan is not run."""
    var seven = _envelope(UInt64(7), _len_field(14, _sqlite_record()))
    assert_equal(
        _refusal_of(seven),
        PLAN_WIRE_WRITE_TARGET_VERSION_UNDERSTATED
        + ": these bytes carry `WireWriteTarget.database` (field 14) and"
        " declare format_version=7, but a database write target MUST declare"
        " at least 8. A reader that does not know field 14 skips it, runs the"
        " query and writes no row. Set format_version=8 on the envelope.",
        "the database arm under version 7",
    )


def test_a_database_arm_with_no_kind_is_refused() raises:
    var record = _string_field(2, String("/data/app.db"))
    record.extend(_string_field(8, String("orders")))
    record.extend(_varint_field(9, UInt64(1)))
    assert_equal(
        _refusal_of(_database_envelope(record^)),
        PLAN_WIRE_DATABASE_KIND_UNSPECIFIED
        + ": the database write target's `kind` is unset.",
        "kind unset",
    )
    assert_equal(
        _refusal_of(_database_envelope(List[UInt8]())),
        PLAN_WIRE_DATABASE_KIND_UNSPECIFIED
        + ": the database write target's `kind` is unset.",
        "an empty database arm",
    )


def test_a_kind_this_build_does_not_write_is_refused() raises:
    var kinds = List[UInt64]()
    kinds.append(UInt64(3))
    kinds.append(UInt64(9))
    for i in range(len(kinds)):
        var record = _database_record(
            kinds[i], String("/data/app.db"), String("orders"), 1
        )
        assert_equal(
            _refusal_of(_database_envelope(record^)),
            PLAN_WIRE_DATABASE_KIND_UNSUPPORTED
            + ": the database write target's `kind` is "
            + String(Int(kinds[i]))
            + ", and this build writes SQLite and Postgres (kinds 1 and 2).",
            "kind " + String(Int(kinds[i])),
        )


def test_a_sqlite_target_with_no_path_is_refused() raises:
    var record = _database_record(1, String(""), String("orders"), 1)
    assert_equal(
        _refusal_of(_database_envelope(record^)),
        PLAN_WIRE_DATABASE_PATH_EMPTY
        + ": the SQLite write target has no database file; `path` is empty.",
        "empty path",
    )


def test_a_sqlite_target_with_a_relative_path_is_refused() raises:
    var record = _database_record(1, String("data/app.db"), String("orders"), 1)
    assert_equal(
        _refusal_of(_database_envelope(record^)),
        PLAN_WIRE_DATABASE_PATH_RELATIVE
        + ": the SQLite write target's database file `data/app.db` is not an"
        " absolute path. A relative path names a different file on every"
        " machine that runs the plan.",
        "relative path",
    )


def test_a_sqlite_target_with_a_server_field_is_refused() raises:
    var cases = List[String]()
    cases.append("host")
    cases.append("port")
    cases.append("database")
    cases.append("tls")
    cases.append("schema")
    cases.append("access")
    for i in range(len(cases)):
        var record = _sqlite_record()
        if cases[i] == "host":
            record.extend(_string_field(3, String("db.example")))
        elif cases[i] == "port":
            record.extend(_varint_field(4, UInt64(5432)))
        elif cases[i] == "database":
            record.extend(_string_field(5, String("app")))
        elif cases[i] == "tls":
            record.extend(_varint_field(6, UInt64(1)))
        elif cases[i] == "schema":
            record.extend(_string_field(7, String("public")))
        else:
            record.extend(_len_field(10, _string_field(1, String("pg-main"))))
        assert_equal(
            _refusal_of(_database_envelope(record^)),
            PLAN_WIRE_DATABASE_FIELD_NOT_ALLOWED
            + ": the SQLite write target sets `"
            + cases[i]
            + "`, which only a server kind has.",
            "the server field " + cases[i],
        )


def test_a_database_target_with_no_table_is_refused() raises:
    var record = _database_record(1, String("/data/app.db"), String(""), 1)
    assert_equal(
        _refusal_of(_database_envelope(record^)),
        PLAN_WIRE_DATABASE_TABLE_EMPTY
        + ": the database write target has no table name; `table` is empty.",
        "empty table",
    )


def test_a_database_target_with_no_mode_or_an_unknown_one_is_refused() raises:
    var modes = List[UInt64]()
    modes.append(UInt64(0))
    modes.append(UInt64(5))
    for i in range(len(modes)):
        var record = _database_record(
            1, String("/data/app.db"), String("orders"), modes[i]
        )
        assert_equal(
            _refusal_of(_database_envelope(record^)),
            PLAN_WIRE_DATABASE_MODE_INVALID
            + ": the database write target's `mode` is "
            + String(Int(modes[i]))
            + ", which is not one of 1 (create), 2 (replace), 3 (append or"
            " create) or 4 (delete rows or create).",
            "mode " + String(Int(modes[i])),
        )


def test_a_database_target_with_a_file_format_codec_or_partition_by_is_refused() raises:
    var message = (
        PLAN_WIRE_DATABASE_FORMAT_NOT_ALLOWED
        + ": the database write target sets a file `format`, `codec`,"
        " `partition_by` or `csv`; each belongs to the file arm and must be"
        " unset here."
    )
    var with_format = _len_field(14, _sqlite_record())
    with_format.extend(_varint_field(2, UInt64(1)))
    assert_equal(
        _refusal_of(_envelope(UInt64(8), with_format^)), message, "format set"
    )
    var with_codec = _len_field(14, _sqlite_record())
    with_codec.extend(_varint_field(3, UInt64(2)))
    assert_equal(
        _refusal_of(_envelope(UInt64(8), with_codec^)), message, "codec set"
    )
    var with_partition = _len_field(14, _sqlite_record())
    with_partition.extend(_string_field(5, String("day")))
    assert_equal(
        _refusal_of(_envelope(UInt64(8), with_partition^)),
        message,
        "partition_by set",
    )
    # CSV options (field 6, even empty) under version 9, the floor they
    # declare.
    var with_csv = _len_field(14, _sqlite_record())
    with_csv.extend(_len_field(6, List[UInt8]()))
    assert_equal(
        _refusal_of(_envelope(UInt64(9), with_csv^)), message, "csv set"
    )


def test_a_write_target_with_no_destination_is_still_the_empty_path_refusal() raises:
    """Neither arm set is what an empty file path always was."""
    var record = _varint_field(2, UInt64(1))
    record.extend(_varint_field(3, UInt64(2)))
    var refusal = _refusal_of(_envelope(UInt64(5), record^))
    assert_true(
        refusal.startswith(
            PLAN_WIRE_UNSUPPORTED_WRITE_TARGET
            + ": the write target's `path` is EMPTY."
        ),
        "got: " + refusal,
    )


# ---- the encode refusals ----------------------------------------------------------------


def _encode_refusal(target: DatabaseTableTarget) raises -> String:
    try:
        _ = plan_to_bytes_with_database_target(_plan(), target)
    except e:
        return String(e)
    raise Error("the encoder accepted a target it should refuse")


def test_the_encoder_refuses_the_targets_the_decoder_refuses() raises:
    assert_equal(
        _encode_refusal(
            DatabaseTableTarget(String(""), String("orders"), DATABASE_WRITE_CREATE)
        ),
        PLAN_WIRE_DATABASE_PATH_EMPTY
        + ": the SQLite write target has no database file; `path` is empty.",
        "encode: empty path",
    )
    assert_equal(
        _encode_refusal(
            DatabaseTableTarget(
                String("app.db"), String("orders"), DATABASE_WRITE_CREATE
            )
        ),
        PLAN_WIRE_DATABASE_PATH_RELATIVE
        + ": the SQLite write target's database file `app.db` is not an"
        " absolute path. A relative path names a different file on every"
        " machine that runs the plan.",
        "encode: relative path",
    )
    assert_equal(
        _encode_refusal(
            DatabaseTableTarget(
                String("/data/app.db"), String(""), DATABASE_WRITE_CREATE
            )
        ),
        PLAN_WIRE_DATABASE_TABLE_EMPTY
        + ": the database write target has no table name; `table` is empty.",
        "encode: empty table",
    )
    assert_equal(
        _encode_refusal(
            DatabaseTableTarget(String("/data/app.db"), String("orders"), 0)
        ),
        PLAN_WIRE_DATABASE_MODE_INVALID
        + ": the database write target's `mode` is 0, which is not one of 1"
        " (create), 2 (replace), 3 (append or create) or 4 (delete rows or"
        " create).",
        "encode: no mode",
    )
    assert_equal(
        _encode_refusal(
            DatabaseTableTarget(String("/data/app.db"), String("orders"), 5)
        ),
        PLAN_WIRE_DATABASE_MODE_INVALID
        + ": the database write target's `mode` is 5, which is not one of 1"
        " (create), 2 (replace), 3 (append or create) or 4 (delete rows or"
        " create).",
        "encode: unknown mode",
    )


# ---- the dropped target ---------------------------------------------------------------------


def test_plan_from_bytes_refuses_a_database_envelope_and_names_the_table() raises:
    var bytes = plan_to_bytes_with_database_target(
        _plan(),
        DatabaseTableTarget(
            String("/data/app.db"), String("orders"), DATABASE_WRITE_APPEND_OR_CREATE
        ),
    )
    var refusal = String("")
    try:
        _ = plan_from_bytes(bytes.copy())
    except e:
        refusal = String(e)
    assert_equal(
        refusal,
        PLAN_WIRE_WRITE_TARGET_DROPPED
        + ": these bytes carry a write target (sqlite:/data/app.db"
        " table=orders) and `plan_from_bytes` returns a `LogicalPlan`, which"
        " cannot express one. Returning the plan alone would run the query and"
        " return rows with NOTHING WRITTEN and no error — call"
        " `plan_envelope_from_bytes` instead, or"
        " `komira_plan_endpoint.execute_plan_bytes`, which performs the"
        " write.",
        "plan_from_bytes on a database envelope",
    )


def main() raises:
    var suite = TestSuite()
    suite.test[test_plan_wire_database_target_version]()
    suite.test[test_database_target_round_trips_every_field_of_the_sqlite_arm]()
    suite.test[test_the_later_destination_arm_wins_on_decode]()
    suite.test[test_a_database_arm_under_version_five_is_refused_as_understated]()
    suite.test[test_a_database_arm_under_version_six_is_refused_as_understated]()
    suite.test[test_a_database_arm_under_version_seven_is_refused_as_understated]()
    suite.test[test_a_database_arm_with_no_kind_is_refused]()
    suite.test[test_a_kind_this_build_does_not_write_is_refused]()
    suite.test[test_a_sqlite_target_with_no_path_is_refused]()
    suite.test[test_a_sqlite_target_with_a_relative_path_is_refused]()
    suite.test[test_a_sqlite_target_with_a_server_field_is_refused]()
    suite.test[test_a_database_target_with_no_table_is_refused]()
    suite.test[test_a_database_target_with_no_mode_or_an_unknown_one_is_refused]()
    suite.test[test_a_database_target_with_a_file_format_codec_or_partition_by_is_refused]()
    suite.test[test_a_write_target_with_no_destination_is_still_the_empty_path_refusal]()
    suite.test[test_the_encoder_refuses_the_targets_the_decoder_refuses]()
    suite.test[test_plan_from_bytes_refuses_a_database_envelope_and_names_the_table]()
    suite^.run()
