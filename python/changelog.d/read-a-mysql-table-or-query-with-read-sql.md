- **Read a MySQL table or query with `read_sql`, `read_sql_query`, `read_sql_table` and polars'
  `read_database` and `read_database_uri`.** The readers also take a connection string of
  `mysql://<user>:<password>@<host>[:<port>]/<database>` (also `mysql+<driver>://`, the driver ignored;
  the port is 3306 when left out) and return a frame read through komira's own MySQL client over TLS
  that is always verified (no `PyMySQL`, `mysqlclient` or other driver module is imported). The string
  takes no query parameter. The user and password, percent-decoded, are sealed in the session as a login
  under a generated credential name (`uri.` and 16 hex digits of the SHA-256 of
  `mysql://<user>@<host>:<port>/<database>`) and reach the library only through its credential calls: the
  plan holds the host, port, database, TLS mode, the table or the query text, and that name, and no
  message, log record or repr holds the string, the user or the password. A table is read from the
  database of the string; `read_sql` tries a name as a table and then as a query; a query is sent as
  written. `params` is refused (`UnsupportedOperation`) because MySQL's `COM_QUERY` takes none: write the
  values into the text. `schema` of `read_sql_table` is refused, and so is `partition_on` of
  `read_database_uri` (`DATABASE_PARTITION_UNSUPPORTED`), because one snapshot cannot be shared between
  connections. A read runs in a read-only transaction with a consistent snapshot, so a table of a storage
  engine without one (MyISAM) is refused (`DATABASE_SNAPSHOT_UNAVAILABLE`, an `UnsupportedOperation`); a
  name that matches more than one table is `DATABASE_TABLE_AMBIGUOUS`. A DECIMAL column of up to 38
  digits and a TIMESTAMP column (a timestamp with the time zone `UTC`) are read; with the default
  `coerce_float=True` the pandas-shaped readers cast every DECIMAL column to `float64`, and
  `coerce_float=False` and polars' readers keep the decimal. The columns are learned when the reader is
  called, so a missing table, a column type komira does not read (`DATABASE_TYPE_UNSUPPORTED`), a refused
  login (`DATABASE_AUTH_FAILED`, `DATABASE_AUTH_METHOD_UNSUPPORTED`, a `CredentialsError`) and a server
  that offers no TLS or whose certificate does not verify (`DATABASE_TLS_REQUIRED`,
  `DATABASE_TLS_VERIFY_FAILED`, a `StorageError`) raise there. A string with no user, no database, a
  Unix-domain socket host, a bad port or a query parameter raises `UnsupportedOperation`
  (`DATABASE_LOCATION_REFUSED`), and one with no password raises `CredentialsError`
  (`CREDENTIAL_UNBOUND`); komira reads no option file and no environment variable. A string of another
  server, such as `mssql://`, is still refused. Needs a libkomira that reads MySQL.
