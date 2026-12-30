"""A client for the MySQL client/server protocol: the v10 handshake, the TLS
upgrade (verified, always), caching_sha2_password authentication, and
COM_QUERY with its text resultset, COM_STMT_PREPARE for a statement's result
columns, and COM_QUIT. Plaintext logins and every other authentication method
are refused by name.

The connection is poll-shaped over a TCP stream the caller connected: it never
blocks, and tells the caller which way to wait on its socket.

| name | is |
|---|---|
| `MysqlConnection` | one connection: `poll_connect`, `start_query`, `start_prepare`, `start_quit`, `poll`, `columns`, `take_row`, `affected_rows`, `fd` |
| `MysqlLocation` | the host, port and database; writes `mysql://<host>:<port>/<database>` |
| `MysqlColumn` | a column definition of a resultset |
| `MysqlTextRow` | one row of a text resultset: `column_count`, `is_null`, `value`, `text` |
| `MysqlError` | a refusal: its `code`, `message`, and the server's error number and SQLSTATE |
| `MYSQL_WANT_READ`, `MYSQL_WANT_WRITE`, `MYSQL_CONNECTED`, `MYSQL_COLUMNS`, `MYSQL_ROW`, `MYSQL_DONE` | what the poll calls return |
| `DATABASE_*`, `CREDENTIALS_INVALID`, `STORAGE_MALFORMED` | the codes a `MysqlError` carries |

The design is docs/design/database_source.md, "MySQL: the client/server
protocol, text resultset".
"""

from .connection import (
    MYSQL_COLUMNS,
    MYSQL_CONNECTED,
    MYSQL_DONE,
    MYSQL_ROW,
    MYSQL_WANT_READ,
    MYSQL_WANT_WRITE,
    MysqlConnection,
)
from .errors import (
    CREDENTIALS_INVALID,
    DATABASE_AUTH_FAILED,
    DATABASE_AUTH_METHOD_UNSUPPORTED,
    DATABASE_LOCATION_REFUSED,
    DATABASE_PROTOCOL_UNSUPPORTED,
    DATABASE_QUERY_NOT_ONE_RESULT,
    DATABASE_SERVER_ERROR,
    DATABASE_TLS_REQUIRED,
    DATABASE_TLS_VERIFY_FAILED,
    DATABASE_TRANSPORT,
    MysqlError,
    MysqlLocation,
    STORAGE_MALFORMED,
)
from .packets import MysqlColumn, MysqlTextRow
