# =============================================================================
# db_schema_check — the check that a database still has the columns a binding
# learned.
# =============================================================================
#
# A binding carries the columns its reader learned. Between that and the read
# the table can be altered, so each read compares the columns the database has
# now with the learned ones, by name and Arrow type, and refuses on the first
# difference. Order is not compared: a plan names columns, not positions.
# Nullability is not compared: a database column's NULLs are data, not a type.
# =============================================================================

from arrow.arrow_types import ArrowType
from arrow.schema import Schema

from db_source.db_codes import DATABASE_SCHEMA_CHANGED


def _index_of(schema: Schema, name: String) -> Int:
    for i in range(schema.num_columns()):
        if schema.field_name(i) == name:
            return i
    return -1


def check_schema_unchanged(
    learned: Schema, now: Schema, location: String
) raises:
    """Raise on the first column of `learned` that `now` lacks or holds with
    another Arrow type, or else on the first column of `now` that `learned`
    lacks.

    Raises:
        DATABASE_SCHEMA_CHANGED: `read <location> column=<c>: <reason>`, where
            the reason is `the reader learned <T> and the database now has
            <T>`, `the column is no longer there` or `the column is new`.
    """
    var head = String(DATABASE_SCHEMA_CHANGED) + String(": read ") + location
    for i in range(learned.num_columns()):
        var name = learned.field_name(i)
        var at = _index_of(now, name)
        if at < 0:
            raise Error(
                head
                + String(" column=")
                + name
                + String(": the column is no longer there")
            )
        if learned.field_arrow_type(i) != now.field_arrow_type(at):
            raise Error(
                head
                + String(" column=")
                + name
                + String(": the reader learned ")
                + String(learned.field_arrow_type(i))
                + String(" and the database now has ")
                + String(now.field_arrow_type(at))
            )
    for i in range(now.num_columns()):
        var name = now.field_name(i)
        if _index_of(learned, name) < 0:
            raise Error(
                head + String(" column=") + name + String(": the column is new")
            )
