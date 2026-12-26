"""`db_postgres.wire` — native Postgres pgwire-v3 client (SCRAM-SHA-256 over
TLS, or in plaintext under `prefer` and `disable`).

Opens a TCP connection, negotiates TLS 1.3 (with the SSLRequest preamble;
none under `disable`, and plaintext under `prefer` when the server answers
`N`),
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
  * PgCopyRows     — binary COPY tuples being built, with `pg_copy_in_start`,
    `pg_copy_in_send`, `pg_copy_in_finish` and `pg_copy_in_abort` running
    `COPY ... FROM STDIN (FORMAT binary)` on a PgConnection, and
    `pg_refusal_text` (a server's ErrorResponse without its message text).
  * PgTlsMode      — verify-full (the default), verify-ca, require, prefer
    or disable, with an optional root certificate file; PgSite builds the named refusals
    (`DATABASE_*`, `STORAGE_MALFORMED`).
  * PgSessionOptions — the startup options (`application_name`,
    `search_path`), the session limits (`statement_timeout`,
    `lock_timeout`) and the `synchronous_commit` check a session is opened
    with (`pg_session_sql`, `pg_session_check`).
  * PgListener     — a session that LISTENs on channels and hands out the
    notices (`PgNotice`) it hears as `PgHeard`, listening again after a
    reconnect; `pg_notify` sends notices.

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
from .pg_config import PgSessionOptions
from .pg_copy_frame import (
    PgCopyBatch,
    PgCopyFrame,
    PG_COPY_BATCH,
    PG_COPY_ERR,
    PG_COPY_PENDING,
    PG_COPY_READY,
)
from .pg_copy_in import (
    PgCopyRows,
    PG_COPY_IN_FLUSH_BYTES,
    pg_copy_in_abort,
    pg_copy_in_finish,
    pg_copy_in_send,
    pg_copy_in_start,
    pg_refusal_text,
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
from .pg_listen import (
    PgHeard,
    PgListener,
    PgNotice,
    PG_HEARD_LISTENING,
    PG_HEARD_LOST,
    PG_HEARD_NOTICE,
    PG_HEARD_QUIET,
    PG_LISTEN_PENDING_CAP,
    pg_listen_sql,
    pg_notification,
    pg_notify,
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
from .pg_session import pg_session_check, pg_session_sql
from .pg_tx_op import (
    PgTxAsyncOp,
    TxStep,
    PG_TX_CAS_MISS_MARKER,
)
