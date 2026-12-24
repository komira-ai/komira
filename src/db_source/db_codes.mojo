# =============================================================================
# db_codes — the DATABASE_* error codes a database source raises.
# =============================================================================
#
# Every message of a database source starts with one of these codes, then
# `: `, then the operation and the location. A code is a permanent name: the
# Python package maps it to an exception class by the text before the first
# colon. The location in a message is `sqlite:<path>` or
# `postgres://<host>:<port>/<database>` or
# `mysql://<host>:<port>/<database>` (with ` table=<t>` when a table is
# named); it never carries a credential.
# =============================================================================

comptime DATABASE_AUTH_FAILED: StaticString = "DATABASE_AUTH_FAILED"
"""The server refused the login or the credential did not verify."""

comptime DATABASE_AUTH_METHOD_UNSUPPORTED: StaticString = (
    "DATABASE_AUTH_METHOD_UNSUPPORTED"
)
"""The server asked for an authentication method komira does not speak."""

comptime DATABASE_BUSY: StaticString = "DATABASE_BUSY"
"""The database stayed locked past the busy timeout."""

comptime DATABASE_FILE_NOT_A_DATABASE: StaticString = (
    "DATABASE_FILE_NOT_A_DATABASE"
)
"""The file exists and is not a database of the kind named."""

comptime DATABASE_LOCATION_REFUSED: StaticString = "DATABASE_LOCATION_REFUSED"
"""A location or a binding parameter this source does not read: an empty path,
a `file:` URI, a param no kind defines, a param of the wrong type."""

comptime DATABASE_PARTITION_UNSUPPORTED: StaticString = (
    "DATABASE_PARTITION_UNSUPPORTED"
)
"""A read cannot be split as `partition_on` asks: the column is not an
integer column of the result, or the query cannot be read as a subquery."""

comptime DATABASE_PROTOCOL_UNSUPPORTED: StaticString = (
    "DATABASE_PROTOCOL_UNSUPPORTED"
)
"""The server sent a message the wire protocol client does not read."""

comptime DATABASE_QUERY_NOT_ONE_RESULT: StaticString = (
    "DATABASE_QUERY_NOT_ONE_RESULT"
)
"""The query text is not exactly one statement that returns rows."""

comptime DATABASE_SCHEMA_CHANGED: StaticString = "DATABASE_SCHEMA_CHANGED"
"""The columns the database holds now differ from the columns the binding
learned."""

comptime DATABASE_SERVER_ERROR: StaticString = "DATABASE_SERVER_ERROR"
"""The database refused the statement for a reason with no code of its own."""

comptime DATABASE_SNAPSHOT_UNAVAILABLE: StaticString = (
    "DATABASE_SNAPSHOT_UNAVAILABLE"
)
"""The table's storage engine gives no consistent snapshot to read."""

comptime DATABASE_TABLE_AMBIGUOUS: StaticString = "DATABASE_TABLE_AMBIGUOUS"
"""The table name matches more than one table of the database."""

comptime DATABASE_TABLE_NOT_FOUND: StaticString = "DATABASE_TABLE_NOT_FOUND"
"""The table does not exist."""

comptime DATABASE_TLS_REQUIRED: StaticString = "DATABASE_TLS_REQUIRED"
"""The server does not take TLS and the binding requires it."""

comptime DATABASE_TLS_VERIFY_FAILED: StaticString = "DATABASE_TLS_VERIFY_FAILED"
"""The server's certificate did not verify for its host name."""

comptime DATABASE_TRANSPORT: StaticString = "DATABASE_TRANSPORT"
"""The connection failed or broke before the statement finished."""

comptime DATABASE_TYPE_UNSUPPORTED: StaticString = "DATABASE_TYPE_UNSUPPORTED"
"""A column has a type komira has no Arrow type for."""

comptime DATABASE_VALUE_TYPE_MISMATCH: StaticString = (
    "DATABASE_VALUE_TYPE_MISMATCH"
)
"""A value's storage class is not one its column's type takes."""

comptime DATABASE_VALUE_UNREPRESENTABLE: StaticString = (
    "DATABASE_VALUE_UNREPRESENTABLE"
)
"""A value that the column's Arrow type cannot hold."""
