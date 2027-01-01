# =============================================================================
# test_plan_wire_database_target_postgres.mojo — THE POSTGRES TARGET OF THE
# DATABASE ARM OF `WireWriteTarget`.
# =============================================================================
#
# `WireDatabaseTable` of kind POSTGRES names a server, a database, how the
# connection is encrypted, a schema, a table, a write mode and the NAME of the
# credential that holds the login (`access.credential`, field 10). This file
# holds what that kind promises:
#
#   ROUND TRIP  Every field of a Postgres target survives encode and decode,
#               for every write mode, both tls modes, and an empty schema.
#   THE BYTES   The wire record holds the kind, the server fields and the
#               credential's name, and nothing else: no path, no other access
#               field, and no password or user name, which the target has no
#               field for.
#   REFUSALS    Each decode refusal is a whole message that starts with its own
#               token, and the encoder runs the same checks. Bytes are built by
#               hand from the protobuf framing, because the encoder cannot
#               write the envelopes most of these legs need.
#
# Every message is compared by exact equality.
# =============================================================================

from std.testing import TestSuite, assert_equal, assert_false, assert_true

from arrow.arrow_types import ArrowType
from arrow.schema import Field, Schema, SchemaBuilder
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
    DATABASE_TARGET_POSTGRES,
    DATABASE_TARGET_SQLITE,
    DATABASE_TLS_REQUIRE,
    DATABASE_TLS_VERIFY_FULL,
    DATABASE_WRITE_APPEND_OR_CREATE,
    DATABASE_WRITE_CREATE,
    DATABASE_WRITE_DELETE_ROWS_OR_CREATE,
    DATABASE_WRITE_REPLACE,
    DatabaseTableTarget,
    PLAN_WIRE_DATABASE_CREDENTIAL_MISSING,
    PLAN_WIRE_DATABASE_FIELD_NOT_ALLOWED,
    PLAN_WIRE_DATABASE_FORMAT_NOT_ALLOWED,
    PLAN_WIRE_DATABASE_HOST_EMPTY,
    PLAN_WIRE_DATABASE_KIND_UNSUPPORTED,
    PLAN_WIRE_DATABASE_MODE_INVALID,
    PLAN_WIRE_DATABASE_NAME_EMPTY,
    PLAN_WIRE_DATABASE_PORT_INVALID,
    PLAN_WIRE_DATABASE_TABLE_EMPTY,
    PLAN_WIRE_DATABASE_TLS_INVALID,
    PLAN_WIRE_WRITE_TARGET_DROPPED,
    plan_envelope_from_bytes,
    plan_from_bytes,
    plan_to_bytes,
    plan_to_bytes_with_database_target,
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


def _database_envelope(var record: List[UInt8]) raises -> List[UInt8]:
    """A version-8 envelope whose target is the database arm (field 14)."""
    var out = _varint_field(1, UInt64(8))
    out.extend(_plan_field())
    out.extend(_len_field(3, _len_field(14, record^)))
    return out^


def _access(credential: String) -> List[UInt8]:
    """Field 10 of `WireDatabaseTable`: an `access` that names a credential."""
    return _len_field(10, _string_field(1, credential))


def _record(
    host: String,
    port: UInt64,
    database: String,
    tls: UInt64,
    table: String,
    mode: UInt64,
    var access: List[UInt8],
) -> List[UInt8]:
    """A `WireDatabaseTable` of kind POSTGRES with the fields every case sets;
    a field left empty or 0 is not written, and `access` is the whole framed
    field 10 or nothing."""
    var out = _varint_field(1, UInt64(2))
    if host.byte_length() != 0:
        out.extend(_string_field(3, host))
    if port != 0:
        out.extend(_varint_field(4, port))
    if database.byte_length() != 0:
        out.extend(_string_field(5, database))
    if tls != 0:
        out.extend(_varint_field(6, tls))
    if table.byte_length() != 0:
        out.extend(_string_field(8, table))
    if mode != 0:
        out.extend(_varint_field(9, mode))
    out.extend(access^)
    return out^


def _good_record() -> List[UInt8]:
    return _record(
        String("db.example.com"),
        UInt64(5432),
        String("app"),
        UInt64(1),
        String("orders"),
        UInt64(3),
        _access(String("pg-main")),
    )


def _refusal_of(bytes: List[UInt8]) raises -> String:
    """The message `plan_envelope_from_bytes` raises for `bytes`; the test fails
    when it does not raise."""
    try:
        _ = plan_envelope_from_bytes(bytes.copy())
    except e:
        return String(e)
    raise Error("the bytes were accepted; a refusal was expected")


def _encode_refusal(target: DatabaseTableTarget) raises -> String:
    try:
        _ = plan_to_bytes_with_database_target(_plan(), target)
    except e:
        return String(e)
    raise Error("the encoder accepted a target it should refuse")


def _contains(bytes: List[UInt8], text: String) -> Bool:
    """Whether the bytes hold the text's bytes in a row."""
    var needle = text.as_bytes()
    var n = len(needle)
    if n == 0 or len(bytes) < n:
        return False
    for start in range(len(bytes) - n + 1):
        var same = True
        for k in range(n):
            if bytes[start + k] != needle[k]:
                same = False
                break
        if same:
            return True
    return False


def _postgres(
    schema: String, table: String, mode: Int, tls: Int
) -> DatabaseTableTarget:
    return DatabaseTableTarget.postgres(
        String("db.example.com"),
        5432,
        String("app"),
        tls,
        schema,
        table,
        mode,
        String("pg-main"),
    )


# ---- the round trip ---------------------------------------------------------------


def test_postgres_target_round_trips_every_field() raises:
    """Host, port, database, tls, schema, table, mode and the credential name
    come back as written for every write mode and both tls modes."""
    var modes = List[Int]()
    modes.append(DATABASE_WRITE_CREATE)
    modes.append(DATABASE_WRITE_REPLACE)
    modes.append(DATABASE_WRITE_APPEND_OR_CREATE)
    modes.append(DATABASE_WRITE_DELETE_ROWS_OR_CREATE)
    for i in range(len(modes)):
        var tls = DATABASE_TLS_VERIFY_FULL if i % 2 == 0 else DATABASE_TLS_REQUIRE
        var bytes = plan_to_bytes_with_database_target(
            _plan(), _postgres(String("sales"), String("o\"rders; --"), modes[i], tls)
        )
        var decoded = plan_envelope_from_bytes(bytes^)
        assert_false(
            Bool(decoded.write_target),
            "a database arm must not decode as a file target",
        )
        var back = decoded.database_target.value().copy()
        assert_equal(back.kind, DATABASE_TARGET_POSTGRES, "kind")
        assert_equal(back.path, "", "a Postgres target has no path")
        assert_equal(back.host, "db.example.com", "host")
        assert_equal(back.port, 5432, "port")
        assert_equal(back.database, "app", "database")
        assert_equal(back.tls, tls, "tls " + String(tls))
        assert_equal(back.schema, "sales", "schema")
        assert_equal(back.table, "o\"rders; --", "the table name as written")
        assert_equal(back.mode, modes[i], "mode " + String(modes[i]))
        assert_equal(back.credential, "pg-main", "the credential name")


def test_postgres_target_with_an_empty_schema_round_trips() raises:
    """An empty schema means the server's default and is written as unset."""
    var bytes = plan_to_bytes_with_database_target(
        _plan(),
        _postgres(
            String(""),
            String("orders"),
            DATABASE_WRITE_CREATE,
            DATABASE_TLS_REQUIRE,
        ),
    )
    var back = plan_envelope_from_bytes(bytes^).database_target.value().copy()
    assert_equal(back.schema, "", "the empty schema")
    assert_equal(
        back.describe(),
        "postgres://db.example.com:5432/app table=orders",
        "the location without a schema",
    )


def test_postgres_target_describes_its_location() raises:
    """The location grammar of the database read design, with no credential
    and no connection string in it."""
    var target = _postgres(
        String("sales"),
        String("orders"),
        DATABASE_WRITE_CREATE,
        DATABASE_TLS_VERIFY_FULL,
    )
    assert_equal(
        target.describe(),
        "postgres://db.example.com:5432/app table=sales.orders",
        "describe",
    )
    var sqlite = DatabaseTableTarget(
        String("/data/app.db"), String("orders"), DATABASE_WRITE_CREATE
    )
    assert_equal(sqlite.kind, DATABASE_TARGET_SQLITE, "the SQLite constructor")
    assert_equal(sqlite.credential, "", "a SQLite target names no credential")


# ---- the bytes ---------------------------------------------------------------------


def test_postgres_target_wire_record_holds_the_credential_name_only() raises:
    """The record is kind POSTGRES with the server fields and
    `access.credential`; no path, no other access field, and the envelope still
    declares version 8."""
    var bytes = plan_to_bytes_with_database_target(
        _plan(),
        _postgres(
            String("sales"),
            String("orders"),
            DATABASE_WRITE_REPLACE,
            DATABASE_TLS_REQUIRE,
        ),
    )
    var env = decode_proto[WirePlanEnvelope](bytes.copy())
    assert_equal(Int(env.format_version), 8, "format_version")
    var wt = env.write_target.value().copy()
    assert_equal(wt._oneof0_case, 2, "the database arm is the one set")
    assert_equal(wt.format.number(), 0, "format stays unset")
    assert_equal(wt.codec.number(), 0, "codec stays unset")
    ref t = wt.database.value()
    assert_equal(t.kind.number(), 2, "kind is POSTGRES")
    assert_equal(t.path, "", "path stays empty")
    assert_equal(t.host, "db.example.com", "wire host")
    assert_equal(Int(t.port), 5432, "wire port")
    assert_equal(t.database, "app", "wire database")
    assert_equal(t.tls.number(), 2, "wire tls is REQUIRE")
    assert_equal(t.schema, "sales", "wire schema")
    assert_equal(t.table, "orders", "wire table")
    assert_equal(t.mode.number(), 2, "wire mode is REPLACE")
    ref a = t.access.value()
    assert_equal(a.credential, "pg-main", "access.credential")
    assert_equal(a.endpoint, "", "access.endpoint stays empty")
    assert_equal(a.region, "", "access.region stays empty")
    assert_equal(a.addressing.number(), 0, "access.addressing stays unset")
    assert_equal(a.signing_service, "", "access.signing_service stays empty")
    assert_true(_contains(bytes, String("pg-main")), "the credential name is written")
    assert_false(
        _contains(bytes, String("hunter2")),
        "a password never reaches the bytes: the target has no field for one",
    )


# ---- the refusals ------------------------------------------------------------------


def test_a_postgres_target_that_decodes_is_accepted() raises:
    var back = plan_envelope_from_bytes(_database_envelope(_good_record()))
    var target = back.database_target.value().copy()
    assert_equal(target.kind, DATABASE_TARGET_POSTGRES, "kind")
    assert_equal(target.host, "db.example.com", "host")
    assert_equal(target.schema, "", "an unset schema stays empty")
    assert_equal(target.credential, "pg-main", "the credential name")
    assert_equal(target.mode, DATABASE_WRITE_APPEND_OR_CREATE, "mode")


def test_a_postgres_target_with_a_path_is_refused() raises:
    var record = _good_record()
    record.extend(_string_field(2, String("/data/app.db")))
    assert_equal(
        _refusal_of(_database_envelope(record^)),
        PLAN_WIRE_DATABASE_FIELD_NOT_ALLOWED
        + ": the Postgres write target sets `path`, which only SQLite has.",
        "path on a Postgres target",
    )


def test_a_postgres_target_with_no_host_is_refused() raises:
    var record = _record(
        String(""),
        UInt64(5432),
        String("app"),
        UInt64(1),
        String("orders"),
        UInt64(3),
        _access(String("pg-main")),
    )
    assert_equal(
        _refusal_of(_database_envelope(record^)),
        PLAN_WIRE_DATABASE_HOST_EMPTY
        + ": the Postgres write target has no host; `host` is empty.",
        "empty host",
    )


def test_a_postgres_target_with_a_port_out_of_range_is_refused() raises:
    var ports = List[UInt64]()
    ports.append(UInt64(0))
    ports.append(UInt64(65536))
    ports.append(UInt64(4294967295))
    for i in range(len(ports)):
        var record = _record(
            String("db.example.com"),
            ports[i],
            String("app"),
            UInt64(1),
            String("orders"),
            UInt64(3),
            _access(String("pg-main")),
        )
        assert_equal(
            _refusal_of(_database_envelope(record^)),
            PLAN_WIRE_DATABASE_PORT_INVALID
            + ": the Postgres write target's `port` is "
            + String(Int(ports[i]))
            + ", which is not in 1 to 65535.",
            "port " + String(Int(ports[i])),
        )


def test_a_postgres_target_with_the_edge_ports_is_accepted() raises:
    var ports = List[Int]()
    ports.append(1)
    ports.append(65535)
    for i in range(len(ports)):
        var bytes = plan_to_bytes_with_database_target(
            _plan(),
            DatabaseTableTarget.postgres(
                String("db.example.com"),
                ports[i],
                String("app"),
                DATABASE_TLS_REQUIRE,
                String(""),
                String("orders"),
                DATABASE_WRITE_CREATE,
                String("pg-main"),
            ),
        )
        var back = plan_envelope_from_bytes(bytes^).database_target.value().copy()
        assert_equal(back.port, ports[i], "port " + String(ports[i]))


def test_a_postgres_target_with_no_database_is_refused() raises:
    var record = _record(
        String("db.example.com"),
        UInt64(5432),
        String(""),
        UInt64(1),
        String("orders"),
        UInt64(3),
        _access(String("pg-main")),
    )
    assert_equal(
        _refusal_of(_database_envelope(record^)),
        PLAN_WIRE_DATABASE_NAME_EMPTY
        + ": the Postgres write target has no database name; `database` is"
        " empty.",
        "empty database",
    )


def test_a_postgres_target_with_a_tls_other_than_the_two_is_refused() raises:
    var modes = List[UInt64]()
    modes.append(UInt64(0))
    modes.append(UInt64(3))
    for i in range(len(modes)):
        var record = _record(
            String("db.example.com"),
            UInt64(5432),
            String("app"),
            modes[i],
            String("orders"),
            UInt64(3),
            _access(String("pg-main")),
        )
        assert_equal(
            _refusal_of(_database_envelope(record^)),
            PLAN_WIRE_DATABASE_TLS_INVALID
            + ": the Postgres write target's `tls` is "
            + String(Int(modes[i]))
            + ", which is not 1 (verify-full) or 2 (require).",
            "tls " + String(Int(modes[i])),
        )


def test_a_postgres_target_with_no_credential_is_refused() raises:
    var no_access = _record(
        String("db.example.com"),
        UInt64(5432),
        String("app"),
        UInt64(1),
        String("orders"),
        UInt64(3),
        List[UInt8](),
    )
    var expected = (
        PLAN_WIRE_DATABASE_CREDENTIAL_MISSING
        + ": the Postgres write target names no credential; `access` is absent"
        " or its `credential` is empty."
    )
    assert_equal(
        _refusal_of(_database_envelope(no_access^)), expected, "no access"
    )
    var empty_credential = _record(
        String("db.example.com"),
        UInt64(5432),
        String("app"),
        UInt64(1),
        String("orders"),
        UInt64(3),
        _access(String("")),
    )
    assert_equal(
        _refusal_of(_database_envelope(empty_credential^)),
        expected,
        "an access with an empty credential",
    )


def test_a_postgres_access_that_sets_more_than_the_credential_is_refused() raises:
    var extras = List[String]()
    extras.append("endpoint")
    extras.append("region")
    extras.append("addressing")
    extras.append("signing_service")
    for i in range(len(extras)):
        var inner = _string_field(1, String("pg-main"))
        if extras[i] == "endpoint":
            inner.extend(_string_field(2, String("http://store.example.com")))
        elif extras[i] == "region":
            inner.extend(_string_field(3, String("eu-west-1")))
        elif extras[i] == "addressing":
            inner.extend(_varint_field(4, UInt64(2)))
        else:
            inner.extend(_string_field(5, String("glue")))
        var record = _record(
            String("db.example.com"),
            UInt64(5432),
            String("app"),
            UInt64(1),
            String("orders"),
            UInt64(3),
            _len_field(10, inner^),
        )
        assert_equal(
            _refusal_of(_database_envelope(record^)),
            PLAN_WIRE_DATABASE_FIELD_NOT_ALLOWED
            + ": the Postgres write target's `access` sets `"
            + extras[i]
            + "`, and only `credential` is allowed there.",
            "access." + extras[i],
        )


def test_a_postgres_target_with_no_table_or_mode_is_refused() raises:
    var no_table = _record(
        String("db.example.com"),
        UInt64(5432),
        String("app"),
        UInt64(1),
        String(""),
        UInt64(3),
        _access(String("pg-main")),
    )
    assert_equal(
        _refusal_of(_database_envelope(no_table^)),
        PLAN_WIRE_DATABASE_TABLE_EMPTY
        + ": the database write target has no table name; `table` is empty.",
        "empty table",
    )
    var no_mode = _record(
        String("db.example.com"),
        UInt64(5432),
        String("app"),
        UInt64(1),
        String("orders"),
        UInt64(0),
        _access(String("pg-main")),
    )
    assert_equal(
        _refusal_of(_database_envelope(no_mode^)),
        PLAN_WIRE_DATABASE_MODE_INVALID
        + ": the database write target's `mode` is 0, which is not one of 1"
        " (create), 2 (replace), 3 (append or create) or 4 (delete rows or"
        " create).",
        "no mode",
    )


def _postgres_envelope_with(var extra: List[UInt8]) raises -> List[UInt8]:
    """A version-8 envelope of the good Postgres record with `extra` added to
    the write target, beside the database arm."""
    var out = _varint_field(1, UInt64(8))
    out.extend(_plan_field())
    var target = _len_field(14, _good_record())
    target.extend(extra^)
    out.extend(_len_field(3, target^))
    return out^


def test_a_postgres_target_with_a_file_format_or_partition_by_is_refused() raises:
    var message = (
        PLAN_WIRE_DATABASE_FORMAT_NOT_ALLOWED
        + ": the database write target sets a file `format`, `codec`,"
        " `partition_by` or `csv`; each belongs to the file arm and must be"
        " unset here."
    )
    assert_equal(
        _refusal_of(_postgres_envelope_with(_varint_field(2, UInt64(1)))),
        message,
        "format on a Postgres target",
    )
    assert_equal(
        _refusal_of(_postgres_envelope_with(_string_field(5, String("day")))),
        message,
        "partition_by on a Postgres target",
    )


def test_a_mysql_target_is_still_refused_by_name() raises:
    var record = _varint_field(1, UInt64(3))
    assert_equal(
        _refusal_of(_database_envelope(record^)),
        PLAN_WIRE_DATABASE_KIND_UNSUPPORTED
        + ": the database write target's `kind` is 3, and this build writes"
        " SQLite and Postgres (kinds 1 and 2).",
        "mysql",
    )


def test_the_encoder_refuses_the_postgres_targets_the_decoder_refuses() raises:
    assert_equal(
        _encode_refusal(
            DatabaseTableTarget.postgres(
                String(""),
                5432,
                String("app"),
                DATABASE_TLS_REQUIRE,
                String(""),
                String("orders"),
                DATABASE_WRITE_CREATE,
                String("pg-main"),
            )
        ),
        PLAN_WIRE_DATABASE_HOST_EMPTY
        + ": the Postgres write target has no host; `host` is empty.",
        "encode: empty host",
    )
    assert_equal(
        _encode_refusal(
            DatabaseTableTarget.postgres(
                String("db.example.com"),
                65536,
                String("app"),
                DATABASE_TLS_REQUIRE,
                String(""),
                String("orders"),
                DATABASE_WRITE_CREATE,
                String("pg-main"),
            )
        ),
        PLAN_WIRE_DATABASE_PORT_INVALID
        + ": the Postgres write target's `port` is 65536, which is not in 1"
        " to 65535.",
        "encode: port too high",
    )
    assert_equal(
        _encode_refusal(
            DatabaseTableTarget.postgres(
                String("db.example.com"),
                -1,
                String("app"),
                DATABASE_TLS_REQUIRE,
                String(""),
                String("orders"),
                DATABASE_WRITE_CREATE,
                String("pg-main"),
            )
        ),
        PLAN_WIRE_DATABASE_PORT_INVALID
        + ": the Postgres write target's `port` is -1, which is not in 1 to"
        " 65535.",
        "encode: negative port",
    )
    assert_equal(
        _encode_refusal(
            DatabaseTableTarget.postgres(
                String("db.example.com"),
                5432,
                String(""),
                DATABASE_TLS_REQUIRE,
                String(""),
                String("orders"),
                DATABASE_WRITE_CREATE,
                String("pg-main"),
            )
        ),
        PLAN_WIRE_DATABASE_NAME_EMPTY
        + ": the Postgres write target has no database name; `database` is"
        " empty.",
        "encode: empty database",
    )
    assert_equal(
        _encode_refusal(
            DatabaseTableTarget.postgres(
                String("db.example.com"),
                5432,
                String("app"),
                0,
                String(""),
                String("orders"),
                DATABASE_WRITE_CREATE,
                String("pg-main"),
            )
        ),
        PLAN_WIRE_DATABASE_TLS_INVALID
        + ": the Postgres write target's `tls` is 0, which is not 1"
        " (verify-full) or 2 (require).",
        "encode: no tls",
    )
    assert_equal(
        _encode_refusal(
            DatabaseTableTarget.postgres(
                String("db.example.com"),
                5432,
                String("app"),
                DATABASE_TLS_REQUIRE,
                String(""),
                String("orders"),
                DATABASE_WRITE_CREATE,
                String(""),
            )
        ),
        PLAN_WIRE_DATABASE_CREDENTIAL_MISSING
        + ": the Postgres write target names no credential; `access` is absent"
        " or its `credential` is empty.",
        "encode: no credential",
    )
    assert_equal(
        _encode_refusal(
            DatabaseTableTarget.postgres(
                String("db.example.com"),
                5432,
                String("app"),
                DATABASE_TLS_REQUIRE,
                String(""),
                String(""),
                DATABASE_WRITE_CREATE,
                String("pg-main"),
            )
        ),
        PLAN_WIRE_DATABASE_TABLE_EMPTY
        + ": the database write target has no table name; `table` is empty.",
        "encode: empty table",
    )
    var other = DatabaseTableTarget(
        String("/data/app.db"), String("orders"), DATABASE_WRITE_CREATE
    )
    other.kind = 3
    assert_equal(
        _encode_refusal(other),
        PLAN_WIRE_DATABASE_KIND_UNSUPPORTED
        + ": the database write target's `kind` is 3, and this build writes"
        " SQLite and Postgres (kinds 1 and 2).",
        "encode: a kind this build does not write",
    )


# ---- the dropped target ---------------------------------------------------------------------


def test_plan_from_bytes_names_the_postgres_table_and_no_credential() raises:
    var bytes = plan_to_bytes_with_database_target(
        _plan(),
        _postgres(
            String("sales"),
            String("orders"),
            DATABASE_WRITE_APPEND_OR_CREATE,
            DATABASE_TLS_VERIFY_FULL,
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
        + ": these bytes carry a write target"
        " (postgres://db.example.com:5432/app table=sales.orders) and"
        " `plan_from_bytes` returns a `LogicalPlan`, which cannot express one."
        " Returning the plan alone would run the query and return rows with"
        " NOTHING WRITTEN and no error — call `plan_envelope_from_bytes`"
        " instead, or `komira_plan_endpoint.execute_plan_bytes`, which"
        " performs the write.",
        "plan_from_bytes on a Postgres envelope",
    )


def main() raises:
    var suite = TestSuite()
    suite.test[test_postgres_target_round_trips_every_field]()
    suite.test[test_postgres_target_with_an_empty_schema_round_trips]()
    suite.test[test_postgres_target_describes_its_location]()
    suite.test[test_postgres_target_wire_record_holds_the_credential_name_only]()
    suite.test[test_a_postgres_target_that_decodes_is_accepted]()
    suite.test[test_a_postgres_target_with_a_path_is_refused]()
    suite.test[test_a_postgres_target_with_no_host_is_refused]()
    suite.test[test_a_postgres_target_with_a_port_out_of_range_is_refused]()
    suite.test[test_a_postgres_target_with_the_edge_ports_is_accepted]()
    suite.test[test_a_postgres_target_with_no_database_is_refused]()
    suite.test[test_a_postgres_target_with_a_tls_other_than_the_two_is_refused]()
    suite.test[test_a_postgres_target_with_no_credential_is_refused]()
    suite.test[test_a_postgres_access_that_sets_more_than_the_credential_is_refused]()
    suite.test[test_a_postgres_target_with_no_table_or_mode_is_refused]()
    suite.test[test_a_postgres_target_with_a_file_format_or_partition_by_is_refused]()
    suite.test[test_a_mysql_target_is_still_refused_by_name]()
    suite.test[test_the_encoder_refuses_the_postgres_targets_the_decoder_refuses]()
    suite.test[test_plan_from_bytes_names_the_postgres_table_and_no_credential]()
    suite^.run()
