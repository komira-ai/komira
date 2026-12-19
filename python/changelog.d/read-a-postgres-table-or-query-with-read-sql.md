- **Read a Postgres table or query with `read_sql`, `read_sql_query` and `read_sql_table`.** The three
  readers also take a connection string of `postgresql://<user>:<password>@<host>[:<port>]/<database>`
  (also `postgres://` and `postgresql+<driver>://`, the driver ignored; the port is 5432 when left out),
  with `?sslmode=verify-full` (the default) or `?sslmode=require` as the only query parameter, and return
  a lazy frame read through komira's own Postgres client over TLS (no `psycopg` or other driver module is
  imported). The user and password, percent-decoded, are sealed in the session as a login under a
  generated credential name (`uri.` and 16 hex digits of the SHA-256 of
  `postgresql://<user>@<host>:<port>/<database>`) and reach the library only through its credential
  calls: the plan holds the host, port, database, TLS mode, the schema and table or the query text, and
  that name, and no message, log record or repr holds the string, the user or the password. A table is
  read from the schema `public`, or from `schema=` of `read_sql_table`, with its names matched as
  written; `read_sql` tries a name as a table and then as a query; a query is sent as written, and
  `params` is refused (`UnsupportedOperation`) because a COPY takes none: write the values into the
  text. The columns are learned when the reader is called, so a missing table, a column type komira does
  not read (`DATABASE_TYPE_UNSUPPORTED`), a refused login (`DATABASE_AUTH_FAILED`, a `CredentialsError`)
  and a server that refuses TLS (`DATABASE_TLS_REQUIRED`, a `StorageError`) raise there. A string
  with no user, no database, a Unix-domain socket host, a bad port, a query parameter other than
  `sslmode` or an `sslmode` other than `verify-full` and `require` raises `UnsupportedOperation`
  (`DATABASE_LOCATION_REFUSED`), and one with no password raises `CredentialsError`
  (`CREDENTIAL_UNBOUND`); komira reads no `~/.pgpass` and no environment variable. A `mysql://` string is
  still refused. Needs a libkomira that reads Postgres (ABI 1.14).
