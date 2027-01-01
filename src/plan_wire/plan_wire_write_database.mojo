# =============================================================================
# plan_wire_write_database.mojo — THE DATABASE ARM OF `WireWriteTarget`.
# =============================================================================
#
# `WireWriteTarget.destination` is a oneof: a file (`path = 1`) or a table of a
# database (`database = 14`, `WireDatabaseTable`). This file holds the second
# arm: what the engine reads out of it (`DatabaseTableTarget`), the checks that
# stand between the wire and that value, and the same checks run in the other
# direction by the encoder.
#
# THIS BUILD WRITES SQLITE AND POSTGRES. A `WireDatabaseTable` of another kind
# is refused by name rather than ignored, and so is a field that only a server
# kind has (host, port, database, tls, schema, access) set on a SQLite target,
# or `path` set on a Postgres target. A server target names its login by the
# credential's NAME (`WireSourceAccess.credential`, field 10) and by nothing
# else: no field here can carry a connection string, a password or a user name.
#
# THE TOKENS ARE THIS FILE'S OWN. The codec imports this file, so this file
# cannot import the codec. Each token below starts a whole refusal message, and
# no token is a prefix of another (the door classifies by `startswith`).

from plan_proto.bound_source import AddressingStyleWire, WireSourceAccess
from plan_proto.plan import (
    DatabaseKind,
    DatabaseTlsMode,
    DatabaseWriteMode,
    UdfRef as WireUdfRef,
    WireDatabaseTable,
    WirePlan,
    WirePlanEnvelope,
    WireWriteTarget,
)
from plan_proto.plan_vocabulary import WriteCompression, WriteFormat
from proto_codec import encode_proto

from .plan_wire_admit import (
    PLAN_WIRE_DATABASE_WRITE_MIN_VERSION,
    PLAN_WIRE_WRITE_TARGET_VERSION_UNDERSTATED,
)

comptime PLAN_WIRE_DATABASE_KIND_UNSPECIFIED: String = (
    "PLAN_WIRE_DATABASE_KIND_UNSPECIFIED"
)
"""A database write target whose `kind` is unset."""

comptime PLAN_WIRE_DATABASE_KIND_UNSUPPORTED: String = (
    "PLAN_WIRE_DATABASE_KIND_UNSUPPORTED"
)
"""A database write target of a kind this build does not write: MySQL or a
number the vocabulary does not publish."""

comptime PLAN_WIRE_DATABASE_PATH_EMPTY: String = "PLAN_WIRE_DATABASE_PATH_EMPTY"
"""A SQLite write target with no database file."""

comptime PLAN_WIRE_DATABASE_PATH_RELATIVE: String = (
    "PLAN_WIRE_DATABASE_PATH_RELATIVE"
)
"""A SQLite write target whose database file is not an absolute path. A
relative path names a different file on every machine that runs the plan."""

comptime PLAN_WIRE_DATABASE_FIELD_NOT_ALLOWED: String = (
    "PLAN_WIRE_DATABASE_FIELD_NOT_ALLOWED"
)
"""A write target with a field set that its kind does not have: host, port,
database, tls, schema or access on a SQLite target, or path on a Postgres
target, or anything but the credential name in a Postgres target's access."""

comptime PLAN_WIRE_DATABASE_TABLE_EMPTY: String = (
    "PLAN_WIRE_DATABASE_TABLE_EMPTY"
)
"""A database write target with no table name."""

comptime PLAN_WIRE_DATABASE_MODE_INVALID: String = (
    "PLAN_WIRE_DATABASE_MODE_INVALID"
)
"""A database write target whose `mode` is unset or a number the vocabulary
does not publish."""

comptime PLAN_WIRE_DATABASE_FORMAT_NOT_ALLOWED: String = (
    "PLAN_WIRE_DATABASE_FORMAT_NOT_ALLOWED"
)
"""A database write target with a file `format`, `codec`, `partition_by` or
`csv` set. Each belongs to the file arm."""

comptime PLAN_WIRE_DATABASE_CREDENTIAL_MISSING: String = (
    "PLAN_WIRE_DATABASE_CREDENTIAL_MISSING"
)
"""A Postgres write target with no `access`, or an `access` whose credential
name is empty."""

comptime PLAN_WIRE_DATABASE_HOST_EMPTY: String = (
    "PLAN_WIRE_DATABASE_HOST_EMPTY"
)
"""A Postgres write target with no host."""

comptime PLAN_WIRE_DATABASE_NAME_EMPTY: String = (
    "PLAN_WIRE_DATABASE_NAME_EMPTY"
)
"""A Postgres write target with no database name."""

comptime PLAN_WIRE_DATABASE_PORT_INVALID: String = (
    "PLAN_WIRE_DATABASE_PORT_INVALID"
)
"""A Postgres write target whose port is not in 1 to 65535."""

comptime PLAN_WIRE_DATABASE_TLS_INVALID: String = (
    "PLAN_WIRE_DATABASE_TLS_INVALID"
)
"""A Postgres write target whose `tls` is unset or a number the vocabulary does
not publish. Only verify-full and require are written."""

comptime DATABASE_TARGET_SQLITE: Int = 1
"""The kind of a SQLite target: the number of `DATABASE_KIND_SQLITE`."""

comptime DATABASE_TARGET_POSTGRES: Int = 2
"""The kind of a Postgres target: the number of `DATABASE_KIND_POSTGRES`."""

comptime DATABASE_TLS_VERIFY_FULL: Int = 1
"""Encrypt, and check the server's certificate and its name."""

comptime DATABASE_TLS_REQUIRE: Int = 2
"""Encrypt, and accept any certificate."""

comptime DATABASE_WRITE_CREATE: Int = 1
"""Create the table; refuse when it exists."""

comptime DATABASE_WRITE_REPLACE: Int = 2
"""Drop the table if it exists, then create it."""

comptime DATABASE_WRITE_APPEND_OR_CREATE: Int = 3
"""Append to the table, creating it when it is missing."""

comptime DATABASE_WRITE_DELETE_ROWS_OR_CREATE: Int = 4
"""Delete every row of the table, then write; create the table when missing."""


struct DatabaseTableTarget(Copyable, Movable):
    """The database table a write puts its rows in, as the engine reads it.

    `kind` is `DATABASE_TARGET_SQLITE` or `DATABASE_TARGET_POSTGRES`. `mode` is
    one of the `DATABASE_WRITE_*` comptimes, which hold the numbers of
    `DatabaseWriteMode`. A SQLite target has an absolute local `path` and none
    of the server fields. A Postgres target has `host`, `port`, `database`,
    `tls` (one of the `DATABASE_TLS_*` comptimes), `schema` (empty means the
    server's default) and the NAME of the credential that holds its login; it
    has no `path`. `table` is the name as the user wrote it, which the writer
    quotes as an identifier."""

    var kind: Int
    var path: String
    var host: String
    var port: Int
    var database: String
    var tls: Int
    var schema: String
    var table: String
    var mode: Int
    var credential: String

    def __init__(out self, path: String, table: String, mode: Int):
        self.kind = DATABASE_TARGET_SQLITE
        self.path = path
        self.host = String("")
        self.port = 0
        self.database = String("")
        self.tls = 0
        self.schema = String("")
        self.table = table
        self.mode = mode
        self.credential = String("")

    @staticmethod
    def postgres(
        host: String,
        port: Int,
        database: String,
        tls: Int,
        schema: String,
        table: String,
        mode: Int,
        credential: String,
    ) -> DatabaseTableTarget:
        """A Postgres table: the server, how to encrypt, the schema (empty for
        the server's default), the table, the write mode and the credential's
        name."""
        var target = DatabaseTableTarget(String(""), table, mode)
        target.kind = DATABASE_TARGET_POSTGRES
        target.host = host.copy()
        target.port = port
        target.database = database.copy()
        target.tls = tls
        target.schema = schema.copy()
        target.credential = credential.copy()
        return target^

    def describe(self) -> String:
        """`sqlite:<path> table=<table>` for SQLite, and
        `postgres://<host>:<port>/<database> table=<schema>.<table>` for
        Postgres (`table=<table>` when the schema is empty): the location
        grammar of the database read design. It names no connection string and
        no credential."""
        if self.kind == DATABASE_TARGET_POSTGRES:
            var qualified = self.table.copy()
            if self.schema.byte_length() != 0:
                qualified = self.schema + "." + self.table
            return (
                "postgres://"
                + self.host
                + ":"
                + String(self.port)
                + "/"
                + self.database
                + " table="
                + qualified
            )
        return "sqlite:" + self.path + " table=" + self.table


def _check_table_and_mode(table: String, mode: Int) raises:
    """The table and mode checks both kinds share."""
    if table.byte_length() == 0:
        raise Error(
            PLAN_WIRE_DATABASE_TABLE_EMPTY
            + ": the database write target has no table name; `table` is empty."
        )
    if (
        mode != DATABASE_WRITE_CREATE
        and mode != DATABASE_WRITE_REPLACE
        and mode != DATABASE_WRITE_APPEND_OR_CREATE
        and mode != DATABASE_WRITE_DELETE_ROWS_OR_CREATE
    ):
        raise Error(
            PLAN_WIRE_DATABASE_MODE_INVALID
            + ": the database write target's `mode` is "
            + String(mode)
            + ", which is not one of 1 (create), 2 (replace), 3 (append or"
            " create) or 4 (delete rows or create)."
        )


def _check_sqlite_fields(path: String, table: String, mode: Int) raises:
    """The checks a SQLite target must pass on either side of the wire."""
    if path.byte_length() == 0:
        raise Error(
            PLAN_WIRE_DATABASE_PATH_EMPTY
            + ": the SQLite write target has no database file; `path` is empty."
        )
    if not path.startswith("/"):
        raise Error(
            PLAN_WIRE_DATABASE_PATH_RELATIVE
            + ": the SQLite write target's database file `"
            + path
            + "` is not an absolute path. A relative path names a different"
            " file on every machine that runs the plan."
        )
    _check_table_and_mode(table, mode)


def _check_postgres_fields(
    host: String,
    port: Int,
    database: String,
    tls: Int,
    credential: String,
    table: String,
    mode: Int,
) raises:
    """The checks a Postgres target must pass on either side of the wire."""
    if host.byte_length() == 0:
        raise Error(
            PLAN_WIRE_DATABASE_HOST_EMPTY
            + ": the Postgres write target has no host; `host` is empty."
        )
    if port < 1 or port > 65535:
        raise Error(
            PLAN_WIRE_DATABASE_PORT_INVALID
            + ": the Postgres write target's `port` is "
            + String(port)
            + ", which is not in 1 to 65535."
        )
    if database.byte_length() == 0:
        raise Error(
            PLAN_WIRE_DATABASE_NAME_EMPTY
            + ": the Postgres write target has no database name; `database` is"
            " empty."
        )
    if tls != DATABASE_TLS_VERIFY_FULL and tls != DATABASE_TLS_REQUIRE:
        raise Error(
            PLAN_WIRE_DATABASE_TLS_INVALID
            + ": the Postgres write target's `tls` is "
            + String(tls)
            + ", which is not 1 (verify-full) or 2 (require)."
        )
    if credential.byte_length() == 0:
        raise Error(
            PLAN_WIRE_DATABASE_CREDENTIAL_MISSING
            + ": the Postgres write target names no credential; `access` is"
            " absent or its `credential` is empty."
        )
    _check_table_and_mode(table, mode)


def check_database_table_target(target: DatabaseTableTarget) raises:
    """Refuse a target the decoder would refuse. The encoder runs it, so bytes
    that no receiver would run are not written."""
    if target.kind == DATABASE_TARGET_SQLITE:
        _check_sqlite_fields(target.path, target.table, target.mode)
    elif target.kind == DATABASE_TARGET_POSTGRES:
        _check_postgres_fields(
            target.host,
            target.port,
            target.database,
            target.tls,
            target.credential,
            target.table,
            target.mode,
        )
    else:
        raise Error(
            PLAN_WIRE_DATABASE_KIND_UNSUPPORTED
            + ": the database write target's `kind` is "
            + String(target.kind)
            + ", and this build writes SQLite and Postgres (kinds 1 and 2)."
        )


def database_target_to_wire(
    target: DatabaseTableTarget,
) raises -> WireWriteTarget:
    """The `WireWriteTarget` of a database table: the database arm, with nothing
    set that the target's kind does not have. A Postgres target writes the
    credential's name as `access.credential` and no other access field.
    `format` and `codec` stay 0 and `partition_by` stays empty."""
    check_database_table_target(target)
    var table: WireDatabaseTable
    if target.kind == DATABASE_TARGET_POSTGRES:
        table = WireDatabaseTable(
            DatabaseKind(DatabaseKind.DATABASE_KIND_POSTGRES),
            String(""),
            target.host,
            UInt32(target.port),
            target.database,
            DatabaseTlsMode(target.tls),
            target.schema,
            target.table,
            DatabaseWriteMode(target.mode),
            Optional(
                WireSourceAccess(
                    target.credential,
                    String(),
                    String(),
                    AddressingStyleWire(0),
                    String(),
                )
            ),
        )
    else:
        table = WireDatabaseTable(
            DatabaseKind(DatabaseKind.DATABASE_KIND_SQLITE),
            target.path,
            String(""),
            UInt32(0),
            String(""),
            DatabaseTlsMode(DatabaseTlsMode.DATABASE_TLS_MODE_UNSPECIFIED),
            String(""),
            target.table,
            DatabaseWriteMode(target.mode),
            None,
        )
    return WireWriteTarget(
        WriteFormat(0),
        WriteCompression(0),
        List[String](),
        None,
        2,
        None,
        Optional(table^),
    )


def _extra_access_field(access: WireSourceAccess) -> String:
    """The name of the first field of `access` other than the credential that
    is set, or empty when none is."""
    if access.endpoint.byte_length() != 0:
        return "endpoint"
    if access.region.byte_length() != 0:
        return "region"
    if access.addressing.number() != 0:
        return "addressing"
    if access.signing_service.byte_length() != 0:
        return "signing_service"
    return String("")


def database_target_from_wire(
    w: WireWriteTarget,
) raises -> DatabaseTableTarget:
    """The database table a decoded database arm names, or a refusal by name.

    Every refusal is a whole message that starts with its token and holds no
    value but the path or the port: kind unset, a kind this build does not
    write, a field the kind does not have, an empty or relative SQLite path, an
    empty Postgres host or database, a Postgres port outside 1 to 65535, a
    `tls` that is not verify-full or require, a missing credential name, an
    empty table, a mode that is unset or unknown, and a file `format`, `codec`
    or `partition_by` on a database target. The caller has checked that the
    database arm is the one set."""
    ref d = w.database.value()
    var kind = d.kind.number()
    if kind == DatabaseKind.DATABASE_KIND_UNSPECIFIED:
        raise Error(
            PLAN_WIRE_DATABASE_KIND_UNSPECIFIED
            + ": the database write target's `kind` is unset."
        )
    if (
        kind != DatabaseKind.DATABASE_KIND_SQLITE
        and kind != DatabaseKind.DATABASE_KIND_POSTGRES
    ):
        raise Error(
            PLAN_WIRE_DATABASE_KIND_UNSUPPORTED
            + ": the database write target's `kind` is "
            + String(kind)
            + ", and this build writes SQLite and Postgres (kinds 1 and 2)."
        )
    var result: DatabaseTableTarget
    if kind == DatabaseKind.DATABASE_KIND_SQLITE:
        var server_field = String("")
        if d.host.byte_length() != 0:
            server_field = "host"
        elif d.port != 0:
            server_field = "port"
        elif d.database.byte_length() != 0:
            server_field = "database"
        elif d.tls.number() != 0:
            server_field = "tls"
        elif d.schema.byte_length() != 0:
            server_field = "schema"
        elif d.access:
            server_field = "access"
        if server_field.byte_length() != 0:
            raise Error(
                PLAN_WIRE_DATABASE_FIELD_NOT_ALLOWED
                + ": the SQLite write target sets `"
                + server_field
                + "`, which only a server kind has."
            )
        _check_sqlite_fields(d.path, d.table, d.mode.number())
        result = DatabaseTableTarget(d.path, d.table, d.mode.number())
    else:
        if d.path.byte_length() != 0:
            raise Error(
                PLAN_WIRE_DATABASE_FIELD_NOT_ALLOWED
                + ": the Postgres write target sets `path`, which only SQLite"
                " has."
            )
        var credential = String("")
        if d.access:
            var extra = _extra_access_field(d.access.value())
            if extra.byte_length() != 0:
                raise Error(
                    PLAN_WIRE_DATABASE_FIELD_NOT_ALLOWED
                    + ": the Postgres write target's `access` sets `"
                    + extra
                    + "`, and only `credential` is allowed there."
                )
            credential = d.access.value().credential
        _check_postgres_fields(
            d.host,
            Int(d.port),
            d.database,
            d.tls.number(),
            credential,
            d.table,
            d.mode.number(),
        )
        result = DatabaseTableTarget.postgres(
            d.host,
            Int(d.port),
            d.database,
            d.tls.number(),
            d.schema,
            d.table,
            d.mode.number(),
            credential,
        )
    if (
        w.format.number() != 0
        or w.codec.number() != 0
        or len(w.partition_by) > 0
        or w.csv
    ):
        raise Error(
            PLAN_WIRE_DATABASE_FORMAT_NOT_ALLOWED
            + ": the database write target sets a file `format`, `codec`,"
            " `partition_by` or `csv`; each belongs to the file arm and must be"
            " unset here."
        )
    return result^


def database_envelope_bytes(
    var plan: WirePlan, target: DatabaseTableTarget
) raises -> List[UInt8]:
    """The envelope bytes of a plan and a database table to write it to.

    The envelope declares `PLAN_WIRE_DATABASE_WRITE_MIN_VERSION` (8), so a
    reader that does not know the database arm refuses these bytes by version
    instead of running the query and writing no row. The target is checked
    with the checks the decoder runs (`check_database_table_target`)."""
    return encode_proto[WirePlanEnvelope](
        WirePlanEnvelope(
            PLAN_WIRE_DATABASE_WRITE_MIN_VERSION,
            Optional(plan^),
            Optional(database_target_to_wire(target)),
            List[WireUdfRef](),
        )
    )


def database_arm_target(
    write_target: Optional[WireWriteTarget], format_version: UInt32
) raises -> Optional[DatabaseTableTarget]:
    """The database table a decoded envelope's `write_target` names, or None
    when it is absent or the file arm.

    The database arm under a `format_version` below
    `PLAN_WIRE_DATABASE_WRITE_MIN_VERSION` is refused by
    `PLAN_WIRE_WRITE_TARGET_VERSION_UNDERSTATED`: the version-4 prescan has
    refused any target under 5 already, so this meets 5, 6 and 7. A reader that
    does not know field 14 skips it, runs the query and writes no row."""
    if not write_target or write_target.value()._oneof0_case != 2:
        return None
    if format_version < PLAN_WIRE_DATABASE_WRITE_MIN_VERSION:
        raise Error(
            PLAN_WIRE_WRITE_TARGET_VERSION_UNDERSTATED
            + ": these bytes carry `WireWriteTarget.database` (field 14) and"
            " declare format_version="
            + String(Int(format_version))
            + ", but a database write target MUST declare at least "
            + String(Int(PLAN_WIRE_DATABASE_WRITE_MIN_VERSION))
            + ". A reader that does not know field 14 skips it, runs the query"
            " and writes no row. Set format_version="
            + String(Int(PLAN_WIRE_DATABASE_WRITE_MIN_VERSION))
            + " on the envelope."
        )
    return Optional(database_target_from_wire(write_target.value()))
