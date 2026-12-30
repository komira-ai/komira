# =============================================================================
# db_source_postgres — the two Postgres scan kinds: a table read, and a query
# read.
# =============================================================================
#
# Public surface:
#   POSTGRES_TABLE_KIND_NAME, POSTGRES_QUERY_KIND_NAME
#     — `komira.postgres.table` and `komira.postgres.query`
#   postgres_table_kind_id, postgres_query_kind_id
#     — their kind ids
#   postgres_table_descriptor, postgres_query_descriptor
#     — each kind as the optimizer sees it (postgres_scan_binding.mojo)
#   postgres_table_binding, postgres_query_binding, postgres_binding_from_params
#     — the binding builders: typed, validating, canonical; a param no kind
#       defines, a bad location and an empty name are refused; the binding
#       carries the credential's name and never a value
#   postgres_location
#     — `postgres://<host>:<port>/<database>`, the location every message names
#   postgres_scan_identity_corpus, postgres_table_identity_corpus,
#   postgres_query_identity_corpus
#     — what makes two scans of a kind different, for core's identity audit
#   PgLogin, PgLoginSource
#     — the user and password a credential holds, and what hands them out
#       (postgres_login.mojo)
#   PostgresScanResolver
#     — the tier-2 resolver of one kind, over a login source and the runtime
#       whose reactor its caller passes to each call (postgres_scan_kind.mojo)
#   postgres_table_resolver, postgres_query_resolver
#     — the erased resolvers an engine registers, per login source and runtime
#   POSTGRES_SCAN_BATCH_ROWS
#     — the rows of a batch (postgres_connect.mojo)
#   PgPartition, POSTGRES_SCAN_MAX_CONNECTIONS
#     — a query read split on an integer column, and the most connections
#       that read the splits of one scan (postgres_split.mojo)
#   pg_columns_schema, pg_batch_to_record_batch
#     — the Arrow schema of a COPY's columns and a decoded COPY batch as a
#       RecordBatch (postgres_arrow.mojo)
#   PostgresWriteTarget, PostgresTableWriter
#     — where a table write goes, and the writer of one transaction that makes
#       or empties the table and loads the rows by binary COPY
#       (postgres_table_writer.mojo; the type plan is postgres_write_types.mojo
#       and the SQL postgres_write_sql.mojo)
#   PostgresTableSink
#     — the writer as a `Sink`: `init_sink` begins, `accept_batch` appends,
#       `finish` commits (postgres_table_sink.mojo)
#
# A binding's params are typed: `host`, `port`, `database`, `tls`, then
# `schema` and `table`, or `query` (and a query's partition params); there is
# no connection string and no user or password. The shared pieces (codes, param keys, fingerprint, schema
# check, location check) are in db_source; the wire client is db_postgres's.
# =============================================================================

from db_source_postgres.postgres_arrow import (
    pg_batch_to_record_batch,
    pg_columns_schema,
)
from db_source_postgres.postgres_login import PgLogin, PgLoginSource
from db_source_postgres.postgres_scan_binding import (
    POSTGRES_QUERY_KIND_NAME,
    POSTGRES_TABLE_KIND_NAME,
    postgres_binding_from_params,
    postgres_location,
    postgres_query_binding,
    postgres_query_descriptor,
    postgres_query_identity_corpus,
    postgres_query_kind_id,
    postgres_scan_identity_corpus,
    postgres_table_binding,
    postgres_table_descriptor,
    postgres_table_identity_corpus,
    postgres_table_kind_id,
)
from db_source_postgres.postgres_connect import POSTGRES_SCAN_BATCH_ROWS
from db_source_postgres.postgres_scan_kind import (
    PostgresScanResolver,
    postgres_query_resolver,
    postgres_table_resolver,
)
from db_source_postgres.postgres_split import (
    POSTGRES_SCAN_MAX_CONNECTIONS,
    PgPartition,
)
from db_source_postgres.postgres_table_sink import PostgresTableSink
from db_source_postgres.postgres_table_writer import (
    PostgresTableWriter,
    PostgresWriteTarget,
)
