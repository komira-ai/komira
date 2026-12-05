"""`db_postgres.wire` — native Postgres pgwire-v3 client (SCRAM-SHA-256 over TLS).

Opens a TCP connection, negotiates TLS 1.3 (with the SSLRequest preamble),
completes SCRAM-SHA-256 authentication, runs simple and extended-protocol
queries and reads the result rows.

Public surface:
  * PgConfig       — connection parameters.
  * PgConnection   — one server session (connect / execute / query / close).
  * PgRow / PgRows — result rows over the closed OID set.
  * PgValue        — typed parameter value for extended-protocol binds.
  * PgError        — server ErrorResponse / transport error.
  * PgQueryOp / PgTxAsyncOp — poll-shaped query and transaction operations
    for a reactor-driven caller.
  * PgCopyOutOp    — a poll-shaped `COPY ... TO STDOUT (FORMAT binary)`
    decoded into PgCopyBatch rows, with `pg_describe_columns` and
    `pg_copy_columns` (the column types it reads, refusing the others by
    name) and `pg_cancel` (CancelRequest).
  * PgTlsMode      — verify-full (the default) or require; PgSite builds
    the named refusals (`DATABASE_*`, `STORAGE_MALFORMED`).

Substrate: async_rt (TCP, reactor, DNS), komira_http's TLS layer (s2n),
crypto (SHA-256 / HMAC / PBKDF2 / CSPRNG) and encoding (base64).

Not in this package: connection pooling (a pool belongs to the caller).
"""

from .pg_types import (
    PgError,
    PgValue,
    PgRow,
    PgRows,
    OID_INT8,
    OID_INT4,
    OID_TEXT,
    OID_VARCHAR,
    OID_JSONB,
    OID_UUID,
    OID_TIMESTAMPTZ,
    OID_TEXT_ARRAY,
)
from .connection import (
    PgConfig,
    PgConnection,
    PreparedStatement,
    pg_refuse_auth_method,
)
from .pg_config import PgCancelKey, PgSite, PgTlsMode
from .pg_copy_frame import (
    PgCopyBatch,
    PgCopyFrame,
    PG_COPY_BATCH,
    PG_COPY_ERR,
    PG_COPY_PENDING,
    PG_COPY_READY,
)
from .pg_copy_op import (
    PgCopyOutOp,
    pg_cancel,
    pg_describe_columns,
    pg_send_cancel,
)
from .pg_copy_types import (
    PgCopyColumn,
    pg_copy_columns,
    PG_COL_BIGINT,
    PG_COL_BLOB,
    PG_COL_BOOLEAN,
    PG_COL_DATE,
    PG_COL_DECIMAL,
    PG_COL_DOUBLE,
    PG_COL_FLOAT,
    PG_COL_INTEGER,
    PG_COL_SMALLINT,
    PG_COL_TIME,
    PG_COL_TIMESTAMP,
    PG_COL_TIMESTAMPTZ,
    PG_COL_VARCHAR,
)
from .pg_tls import (
    PgReactorStream,
    PgTlsHandshake,
    pg_reactor_connect,
    pg_ssl_reply_check,
    PG_RECV_DONE,
    PG_RECV_PENDING,
    PG_RECV_EOF,
)
from .pg_query_op import (
    PgQueryOp,
    PgReadFrame,
    PG_OP_PENDING,
    PG_OP_READY,
    PG_OP_ERR,
)
from .pg_tx_op import (
    PgTxAsyncOp,
    TxStep,
    PG_TX_CAS_MISS_MARKER,
)
