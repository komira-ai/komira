# =============================================================================
# db_source_mysql — the two MySQL scan kinds: a table read, and a query read.
# =============================================================================
#
# Public surface:
#   MYSQL_TABLE_KIND_NAME, MYSQL_QUERY_KIND_NAME
#     — `komira.mysql.table` and `komira.mysql.query`
#   mysql_table_kind_id, mysql_query_kind_id
#     — their kind ids
#   mysql_table_descriptor, mysql_query_descriptor
#     — each kind as the optimizer sees it (mysql_scan_binding.mojo)
#   mysql_table_binding, mysql_query_binding, mysql_binding_from_params
#     — the binding builders: typed, validating, canonical; a param no kind
#       defines, a partition key, a bad location, a `tls` other than
#       `verify-full` and an empty name are refused; the binding carries the
#       credential's name and never a value
#   mysql_location
#     — `mysql://<host>:<port>/<database>`, the location every message names
#   mysql_scan_identity_corpus, mysql_table_identity_corpus,
#   mysql_query_identity_corpus
#     — what makes two scans of a kind different, for core's identity audit
#   MysqlScanResolver
#     — the tier-2 resolver of one kind (mysql_scan_kind.mojo)
#   mysql_table_resolver, mysql_query_resolver
#     — the erased resolvers an engine registers
#   MYSQL_SCAN_BATCH_ROWS
#     — the rows of a batch
#   MysqlColumnInfo, mysql_column_from_definition,
#   mysql_column_from_information_schema, mysql_columns_schema
#     — the type table: a column learned from `information_schema` or from a
#       column definition, and the Arrow schema of the columns
#       (mysql_types.mojo)
#   MysqlRowReader
#     — the rows of a text resultset as RecordBatches (mysql_values.mojo)
#   mysql_pushed_conditions, mysql_pushed_limit
#     — the WHERE conditions and the LIMIT a table scan writes for a
#       request (mysql_pushdown.mojo)
#   my_columns_sql, my_select_sql, my_tables_sql, my_quote_identifier,
#   my_quote_literal
#     — the SQL a scan sends (mysql_sql.mojo)
#
# A binding's params are typed: `host`, `port`, `database`, `tls` (always
# `verify-full`), then `table`, or `query`; there is no connection string and
# no user or password. A MySQL read is one split. The shared pieces (codes,
# param keys, fingerprint, schema check, location check, the login seam) are
# in db_source; the wire client is mysql_wire's.
# =============================================================================

from db_source_mysql.mysql_pushdown import (
    mysql_pushed_conditions,
    mysql_pushed_limit,
)
from db_source_mysql.mysql_scan_binding import (
    MYSQL_QUERY_KIND_NAME,
    MYSQL_TABLE_KIND_NAME,
    mysql_binding_from_params,
    mysql_location,
    mysql_query_binding,
    mysql_query_descriptor,
    mysql_query_identity_corpus,
    mysql_query_kind_id,
    mysql_scan_identity_corpus,
    mysql_table_binding,
    mysql_table_descriptor,
    mysql_table_identity_corpus,
    mysql_table_kind_id,
)
from db_source_mysql.mysql_scan_kind import (
    MYSQL_SCAN_BATCH_ROWS,
    MysqlScanResolver,
    mysql_query_resolver,
    mysql_table_resolver,
)
from db_source_mysql.mysql_sql import (
    my_columns_sql,
    my_quote_identifier,
    my_quote_literal,
    my_select_sql,
    my_tables_sql,
)
from db_source_mysql.mysql_types import (
    MysqlColumnInfo,
    mysql_column_from_definition,
    mysql_column_from_information_schema,
    mysql_columns_schema,
)
from db_source_mysql.mysql_values import MysqlRowReader
