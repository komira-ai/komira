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
# THIS BUILD WRITES SQLITE ONLY. A `WireDatabaseTable` of another kind is
# refused by name rather than ignored, and so is a field that only a server kind
# has (host, port, database, tls, schema) set on a SQLite target. The credential
# name (`WireSourceAccess access`, held number 10) is not declared yet, so a
# SQLite target cannot carry one, and no field here can carry a connection
# string, a password or a user name.
#
# THE TOKENS ARE THIS FILE'S OWN. The codec imports this file, so this file
# cannot import the codec. Each token below starts a whole refusal message, and
# no token is a prefix of another (the door classifies by `startswith`).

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
"""A database write target of a kind this build does not write: Postgres, MySQL
or a number the vocabulary does not publish."""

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
"""A SQLite write target with a field set that only a server kind has: host,
port, database, tls or schema."""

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
"""A database write target with a file `format`, `codec` or `partition_by`
set. Each belongs to the file arm."""

comptime DATABASE_WRITE_CREATE: Int = 1
"""Create the table; refuse when it exists."""

comptime DATABASE_WRITE_REPLACE: Int = 2
"""Drop the table if it exists, then create it."""

comptime DATABASE_WRITE_APPEND_OR_CREATE: Int = 3
"""Append to the table, creating it when it is missing."""

comptime DATABASE_WRITE_DELETE_ROWS_OR_CREATE: Int = 4
"""Delete every row of the table, then write; create the table when missing."""


struct DatabaseTableTarget(Copyable, Movable):
    """The SQLite table a write puts its rows in, as the engine reads it.

    `mode` is one of the `DATABASE_WRITE_*` comptimes, which hold the numbers of
    `DatabaseWriteMode`. `path` is an absolute local path; `table` is the name
    as the user wrote it, which the writer quotes as an identifier."""

    var path: String
    var table: String
    var mode: Int

    def __init__(out self, path: String, table: String, mode: Int):
        self.path = path
        self.table = table
        self.mode = mode

    def describe(self) -> String:
        """`sqlite:<path> table=<table>`: the location grammar of the database
        read design. It names no connection string."""
        return "sqlite:" + self.path + " table=" + self.table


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


def check_database_table_target(target: DatabaseTableTarget) raises:
    """Refuse a target the decoder would refuse. The encoder runs it, so bytes
    that no receiver would run are not written."""
    _check_sqlite_fields(target.path, target.table, target.mode)


def database_target_to_wire(
    target: DatabaseTableTarget,
) raises -> WireWriteTarget:
    """The `WireWriteTarget` of a SQLite table: the database arm, kind SQLITE,
    and nothing set that only a server kind has. `format` and `codec` stay 0
    and `partition_by` stays empty."""
    check_database_table_target(target)
    var table = WireDatabaseTable(
        DatabaseKind(DatabaseKind.DATABASE_KIND_SQLITE),
        target.path,
        String(""),
        UInt32(0),
        String(""),
        DatabaseTlsMode(DatabaseTlsMode.DATABASE_TLS_MODE_UNSPECIFIED),
        String(""),
        target.table,
        DatabaseWriteMode(target.mode),
    )
    return WireWriteTarget(
        WriteFormat(0),
        WriteCompression(0),
        List[String](),
        2,
        None,
        Optional(table^),
    )


def database_target_from_wire(
    w: WireWriteTarget,
) raises -> DatabaseTableTarget:
    """The SQLite table a decoded database arm names, or a refusal by name.

    Every refusal is a whole message that starts with its token and holds no
    value but the path: kind unset, a kind this build does not write, a field
    only a server kind has, an empty or relative path, an empty table, a mode
    that is unset or unknown, and a file `format`, `codec` or `partition_by`
    on a database target. The caller has checked that the database arm is the one set."""
    ref d = w.database.value()
    var kind = d.kind.number()
    if kind == DatabaseKind.DATABASE_KIND_UNSPECIFIED:
        raise Error(
            PLAN_WIRE_DATABASE_KIND_UNSPECIFIED
            + ": the database write target's `kind` is unset."
        )
    if kind != DatabaseKind.DATABASE_KIND_SQLITE:
        raise Error(
            PLAN_WIRE_DATABASE_KIND_UNSUPPORTED
            + ": the database write target's `kind` is "
            + String(kind)
            + ", and this build writes SQLite only (kind 1)."
        )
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
    if server_field.byte_length() != 0:
        raise Error(
            PLAN_WIRE_DATABASE_FIELD_NOT_ALLOWED
            + ": the SQLite write target sets `"
            + server_field
            + "`, which only a server kind has."
        )
    _check_sqlite_fields(d.path, d.table, d.mode.number())
    if (
        w.format.number() != 0
        or w.codec.number() != 0
        or len(w.partition_by) > 0
    ):
        raise Error(
            PLAN_WIRE_DATABASE_FORMAT_NOT_ALLOWED
            + ": the database write target sets a file `format`, `codec` or"
            " `partition_by`; each belongs to the file arm and must be unset"
            " here."
        )
    return DatabaseTableTarget(d.path, d.table, d.mode.number())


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
