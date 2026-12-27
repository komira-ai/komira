# =============================================================================
# db_source — what every database scan kind shares: its error codes, the keys
# of its binding params, the codec of a query's bound values, the identity of
# a binding, the schema check of a read, and the check of a file path.
# =============================================================================
#
# Public surface:
#   DATABASE_AUTH_FAILED, DATABASE_AUTH_METHOD_UNSUPPORTED, DATABASE_BUSY,
#   DATABASE_CAST_FAILED, DATABASE_COLUMN_MISMATCH, DATABASE_COMMIT_UNKNOWN,
#   DATABASE_CONSTRAINT_VIOLATED, DATABASE_FILE_NOT_A_DATABASE,
#   DATABASE_LOCATION_REFUSED, DATABASE_PARTITION_UNSUPPORTED,
#   DATABASE_PRIVILEGE_DENIED, DATABASE_PROTOCOL_UNSUPPORTED,
#   DATABASE_QUERY_NOT_ONE_RESULT, DATABASE_SCHEMA_CHANGED,
#   DATABASE_SERVER_ERROR, DATABASE_SNAPSHOT_UNAVAILABLE,
#   DATABASE_TABLE_AMBIGUOUS, DATABASE_TABLE_EXISTS, DATABASE_TABLE_NOT_FOUND,
#   DATABASE_TLS_REQUIRED, DATABASE_TLS_VERIFY_FAILED, DATABASE_TRANSPORT,
#   DATABASE_TYPE_UNSUPPORTED, DATABASE_VALUE_TYPE_MISMATCH,
#   DATABASE_VALUE_UNREPRESENTABLE
#     — the codes a database source raises, and a database write (db_codes.mojo)
#   DB_PARAM_ARG_PREFIX,
#   DB_PARAM_DATABASE,
#   DB_PARAM_HOST,
#   DB_PARAM_PARTITION_COLUMN,
#   DB_PARAM_PARTITION_HI,
#   DB_PARAM_PARTITION_LO,
#   DB_PARAM_PARTITION_NUM,
#   DB_PARAM_PATH,
#   DB_PARAM_PORT,
#   DB_PARAM_QUERY,
#   DB_PARAM_SCHEMA,
#   DB_PARAM_TABLE,
#   DB_PARAM_TLS
#     — the param keys of a binding (db_params.mojo)
#   db_arg_index, db_arg_key, db_args_from_params
#     — the `arg.<i>` keys: build one, read one, read every value in order
#   db_hex_decode, db_hex_encode
#     — the lowercase hex a bytes value rides in
#   db_binding_fingerprint
#     — the fingerprint of a binding: kind name folded with every param
#       (db_fingerprint.mojo)
#   DbLogin, DbLoginSource
#     — the user and password sealed under a credential's name, and the seam
#       that hands them to a resolver (db_login.mojo)
#   check_schema_unchanged
#     — DATABASE_SCHEMA_CHANGED unless the columns now are the columns learned
#       (db_schema_check.mojo)
#   check_server_location
#     — DATABASE_LOCATION_REFUSED for a server location komira will not
#       connect to: an empty or malformed host or database, a port outside
#       1 to 65535, a tls mode other than verify-full or require
#       (db_location.mojo)
#   check_sqlite_path
#     — DATABASE_LOCATION_REFUSED for an empty path or a `file:` URI
#       (db_path.mojo)
#
# The package reads no file and opens no connection. The SQLite kinds are in
# db_source_sqlite.
# =============================================================================

from db_source.db_codes import (
    DATABASE_AUTH_FAILED,
    DATABASE_AUTH_METHOD_UNSUPPORTED,
    DATABASE_BUSY,
    DATABASE_CAST_FAILED,
    DATABASE_COLUMN_MISMATCH,
    DATABASE_COMMIT_UNKNOWN,
    DATABASE_CONSTRAINT_VIOLATED,
    DATABASE_FILE_NOT_A_DATABASE,
    DATABASE_LOCATION_REFUSED,
    DATABASE_PARTITION_UNSUPPORTED,
    DATABASE_PRIVILEGE_DENIED,
    DATABASE_PROTOCOL_UNSUPPORTED,
    DATABASE_QUERY_NOT_ONE_RESULT,
    DATABASE_SCHEMA_CHANGED,
    DATABASE_SERVER_ERROR,
    DATABASE_SNAPSHOT_UNAVAILABLE,
    DATABASE_TABLE_AMBIGUOUS,
    DATABASE_TABLE_EXISTS,
    DATABASE_TABLE_NOT_FOUND,
    DATABASE_TLS_REQUIRED,
    DATABASE_TLS_VERIFY_FAILED,
    DATABASE_TRANSPORT,
    DATABASE_TYPE_UNSUPPORTED,
    DATABASE_VALUE_TYPE_MISMATCH,
    DATABASE_VALUE_UNREPRESENTABLE,
)
from db_source.db_fingerprint import db_binding_fingerprint
from db_source.db_login import DbLogin, DbLoginSource
from db_source.db_params import (
    DB_PARAM_ARG_PREFIX,
    DB_PARAM_DATABASE,
    DB_PARAM_HOST,
    DB_PARAM_PARTITION_COLUMN,
    DB_PARAM_PARTITION_HI,
    DB_PARAM_PARTITION_LO,
    DB_PARAM_PARTITION_NUM,
    DB_PARAM_PATH,
    DB_PARAM_PORT,
    DB_PARAM_QUERY,
    DB_PARAM_SCHEMA,
    DB_PARAM_TABLE,
    DB_PARAM_TLS,
    db_arg_index,
    db_arg_key,
    db_args_from_params,
    db_hex_decode,
    db_hex_encode,
)
from db_source.db_location import check_server_location
from db_source.db_path import check_sqlite_path
from db_source.db_schema_check import check_schema_unchanged
