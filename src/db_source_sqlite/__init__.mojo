# =============================================================================
# db_source_sqlite — the two SQLite scan kinds (a table read, and a query read)
# and the table sink (a table written).
# =============================================================================
#
# Public surface:
#   SQLITE_TABLE_KIND_NAME, SQLITE_QUERY_KIND_NAME
#     — `komira.sqlite.table` and `komira.sqlite.query`
#   sqlite_table_kind_id, sqlite_query_kind_id
#     — their kind ids (238064540 and 1131527260)
#   sqlite_table_descriptor, sqlite_query_descriptor
#     — each kind as the optimizer sees it (sqlite_scan_binding.mojo)
#   sqlite_table_binding, sqlite_query_binding, sqlite_binding_from_params
#     — the binding builders: typed, validating, canonical; a param no kind
#       defines, a `file:` path and a gap in the `arg.<i>` keys are refused
#   sqlite_scan_identity_corpus, sqlite_table_identity_corpus,
#   sqlite_query_identity_corpus
#     — what makes two scans of a kind different, for core's identity audit
#   SqliteScanResolver
#     — the tier-2 resolver of one kind (sqlite_scan_kind.mojo): it pushes a
#       table scan's exact conjuncts into the WHERE (sqlite_pushdown.mojo) and
#       a row limit with no predicate into LIMIT, and `remote_sql` is the
#       statement an open runs; `pushdown=False` pushes neither
#   sqlite_table_resolver, sqlite_query_resolver
#     — the erased resolvers an engine registers
#   SQLITE_BUSY_TIMEOUT_MS, SQLITE_SCAN_BATCH_ROWS
#     — the product busy timeout and the rows of a batch
#   SqliteTableSink
#     — a table of a SQLite file as a `scan_source.sink.Sink`: `init_sink` begins
#       db_sqlite's `SqliteTableWriter`, `accept_batch` appends, `finish` commits;
#       dropped before `finish` it rolls back (sqlite_table_sink.mojo)
#
# A binding's params are typed: `path`, then `table`, or `query` and its
# `arg.<i>` values; there is no connection string. The shared pieces (codes,
# param keys, fingerprint, schema check) are in db_source; the reader is
# db_sqlite's `SqliteTableReader`.
# =============================================================================

from db_source_sqlite.sqlite_scan_binding import (
    SQLITE_QUERY_KIND_NAME,
    SQLITE_TABLE_KIND_NAME,
    sqlite_binding_from_params,
    sqlite_query_binding,
    sqlite_query_descriptor,
    sqlite_query_identity_corpus,
    sqlite_query_kind_id,
    sqlite_scan_identity_corpus,
    sqlite_table_binding,
    sqlite_table_descriptor,
    sqlite_table_identity_corpus,
    sqlite_table_kind_id,
)
from db_source_sqlite.sqlite_scan_kind import (
    SQLITE_BUSY_TIMEOUT_MS,
    SQLITE_SCAN_BATCH_ROWS,
    SqliteScanResolver,
    sqlite_query_resolver,
    sqlite_table_resolver,
)
from db_source_sqlite.sqlite_table_sink import SqliteTableSink
