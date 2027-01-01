# Database sources: reading a SQLite, Postgres or MySQL table or query result into a frame

Status: design, partly built: slices 1 to 4 of [Slices](#slices) are built (SQLite, through `read_sql`, `read_sql_query` and `read_sql_table`, and `komira.pl`'s `read_database` and `read_database_uri` with `partition_on`, and filter and `head` pushdown into a table read), slice 5 (the Postgres client's COPY reader), slice 6 (Postgres, through the three pandas readers), slice 7 (Postgres parallel reads: an exported snapshot, `ctid` splits of a table and `partition_on` ranges of a query, through `komira.pl`'s two readers too), slice 8 (`db_source_postgres_integration`: the pinned PostgreSQL server on the farm, and the Postgres type table held to the pinned DuckDB's `postgres` extension), slice 9 (the MySQL client), slice 10 (MySQL, through the three pandas readers and `komira.pl`'s two, with one split per read and filter and `head` pushdown into a table read) and slice 11 (`db_source_mysql_integration`: the pinned MySQL server on the farm, and the MySQL type table held to the pinned DuckDB's `mysql` extension); the rest is not. Nothing else in this document exists in code unless it is marked **EXISTS**.
**PROPOSED** marks what this design adds. Statements marked *(inferred)* are reasoning, not something
read in code or in a specification. Statements marked *(to confirm)* are DuckDB, pandas or polars
behaviour that this document read from that project's documentation but has not run against the
versions komira pins: DuckDB 1.5.6 (the oracle, [query_semantics_rulings.md](query_semantics_rulings.md)),
pandas 3.0.6 and polars 1.44.2 ([dataframe_surface.md](dataframe_surface.md)).

This document answers komira-ai/komira#2334. It covers reading only. Writing into a database is
komira-ai/komira#2335, and [Where reading stops and writing starts](#where-reading-stops-and-writing-starts)
draws the line.

**The shape the owner set.** komira's language SDKs (Python, TypeScript, Mojo) are frame APIs, and
libkomira's C API takes plans. SQL text is not an SDK door: a separate library or process parses SQL,
builds a logical plan and submits it, and it is designed separately. So this design reads a database
only through frame readers, every feature of it is reachable from a frame, and it adds no
komira-invented SDK name without the owner's yes ([Questions for the owner](#questions-for-the-owner)).

## What a user types

The pandas-shaped readers, with the connection string pandas documents:

```python
import komira

shop = "sqlite:///shop.db"
orders = komira.read_sql_table("orders", shop, columns=["id", "region", "cents"])
eu = orders[orders["region"] == "eu"]            # pushed into SQLite's WHERE: provably the same rows
big = komira.read_sql_query("SELECT id, cents FROM orders WHERE cents > ?", shop, params=[1000])
accounts = komira.read_sql("accounts", f"postgresql://reader:{password}@db.example.com:5432/crm")
totals = eu.groupby("region").agg(total=("cents", "sum")).materialize().to_arrow()
```

The polars-shaped readers, with the URIs polars documents:

```python
import komira.pl as kpl

lf = kpl.read_database("SELECT * FROM accounts", f"postgresql://reader:{password}@db.example.com/crm")
lf = kpl.read_database_uri("SELECT * FROM events", "sqlite:///events.db",
                           partition_on="id", partition_num=8)
lf.filter(kpl.col("kind") == "click").collect()
```

Every result is a lazy frame. Nothing is read until a terminal (`materialize()`, `collect()`, `to_arrow()`)
runs the plan. The connection string never reaches the plan: the SDK parses it into typed fields and
hands the password to the library under a generated credential name
([Connection strings](#connection-strings-and-credentials)).

## What is it for, and what is out of scope?

A user keeps data in an operational database and wants to work on it with komira: join it with Parquet
files, aggregate it, or take a query's result as a frame. Five common tasks in
[docs/tasks/catalogue.json](../tasks/catalogue.json) need this. Their status in the catalogue after slice 11 is in the table:

| rank | question | status today | what this design gives |
|---|---|---|---|
| 20 | load a database query result into a DataFrame | works | `read_sql_query`, `read_sql`, `kpl.read_database`, `kpl.read_database_uri` |
| 86 | read a whole table from Postgres, MySQL or SQLite | works | `read_sql_table`, `read_sql` with a table name |
| 87 | copy a table from one database to another | partial | the read half; the write half is komira-ai/komira#2335 |
| 90 | keep history of changing rows (slowly changing dimension) | partial | reading the history table back; changing it is komira-ai/komira#2335 |
| 91 | query a SQLite file with SQL | works | `read_sql_query` with SQLite's own SQL against the file |

After slice 11, ranks 20 and 86 are `works`: they read all three engines, and the Postgres and MySQL readers have passed their integration runs against a real server; rank 87 stays partial, its read half reading Postgres and MySQL too.

Rank 91 asks for SQL against a SQLite file. Under the frame-only shape it is answered by
`read_sql_query`, whose SQL is SQLite's own text, sent to SQLite as an opaque parameter. komira's own SQL
over a SQLite file arrives with the separate SQL library, which can emit these scan kinds (question 6
asks the owner whether this answer counts).

In scope:

- Three engines, in this order: SQLite, Postgres, MySQL ([Which engines first](#which-engines-first-and-why)).
- Two shapes of read per engine: a whole table, with the frame's projection, filters and row limit
  pushed into the database where the answer is provably the same; and the result of a query the user
  writes in the database's own SQL, passed through as an opaque parameter.
- The pandas-shaped readers `read_sql`, `read_sql_query` and `read_sql_table`, and the polars-shaped
  readers `read_database` and `read_database_uri`, each taking the connection string its library
  documents.
- Passwords for Postgres and MySQL, split out of the connection string by the SDK and carried by name,
  in the model of [credentials_and_writes.md](credentials_and_writes.md).
- A column type mapping per engine, with every unmapped type refused by name.
- One consistent snapshot per scan, and parallel reads where the snapshot survives them.

Out of scope, each refused by name where a user can reach it:

- **SQL text as a door.** No `sqlite_scan`, `postgres_query`, `mysql_query`, `ATTACH`, `DETACH` or
  `db.schema.table` names, from this design. SQL moves to the separate SQL library; a database scan is a
  plan node that library can emit like any SDK, and nothing here depends on it.
- **Public source and credential objects.** No `komira.sqlite`, `komira.postgres`, `komira.mysql`,
  `komira.Password` or `tls=` keyword. The connection string is the one spelling.
- Writing into a database: `to_sql`, `write_database` (komira-ai/komira#2335).
- Another library's connection object as `con` or `connection`: a DB-API connection (`sqlite3`,
  psycopg), an SQLAlchemy engine or connection, an ADBC connection. komira reads through its own drivers.
- Other engines: SQL Server, Oracle, Snowflake, BigQuery, ODBC, ADBC drivers.
- A SQLite file at a remote URL (`s3://.../x.db`). Refused with `STORAGE_URL_REFUSED`.
- **A DuckDB database file is not read or written.** DuckDB is the engine komira is compared against,
  the oracle of [query_semantics_rulings.md](query_semantics_rulings.md), and komira does not embed it.
  komira would need DuckDB's own library to read one *(inferred: no other reader of the format is
  known)*. A `duckdb://` string is refused with `DATABASE_LOCATION_REFUSED`.
- Change data capture, logical replication and streaming reads of a database (`cdc_ingest` is a
  separate package with its own scope).
- Nested and exotic column types in the first slices: arrays, composite types, ranges, enums,
  geometry, network types, intervals. Each is refused by name ([Column types](#column-types)).
- Running a database read on a job manager's hosts. The plan shape is designed here; the pin question
  is the owner's ([Questions for the owner](#questions-for-the-owner)), and the first slices run in one
  process.

## Where the database code lives: inside libkomira

Database support is part of the engine, `libkomira.so`. Every driver (SQLite, Postgres, MySQL) and
every read is Mojo inside that library, and a database read is carried in the logical plan as a scan
of a database kind ([The plan](#the-plan)). The SDKs build frames, which are plans, and call the C API
with plans; none of them holds database code of its own: no driver, no socket, no SQLite library, no
row decoding.

```
Python SDK: parses the connection string;     komira_credential_add / _set / _seal  (the password)
            builds the frame's plan        ─►  komira_plan_stream                    (the plan)
                                                        │
                                  libkomira.so: scan kinds, pushdown, splits,
                                  db_sqlite (libsqlite3), db_postgres/wire, mysql_wire
                                                        │
                                  Arrow C stream back to the SDK ◄────────────────────┘
```

- **The Python SDK** parses the connection string into typed plan fields, sends the password through the
  credential calls, and builds the plan. It does nothing more: it opens no connection and reads no row.
- **The TypeScript and Mojo SDKs** have no database reader until the owner approves their names
  ([Questions for the owner](#questions-for-the-owner), question 4). pandas and polars, which the Python
  names mirror, have no TypeScript or Mojo spelling to copy.
- **No SQL door.** The C API calls this design uses are plan calls and credential calls only; it adds no
  call that takes SQL text or a connection string.

## What exists today

Checked with `git ls-tree` and `git grep` on `main`.

- **EXISTS, three database libraries, none of them a query source.** `src/db`, `src/db_postgres` and
  `src/db_sqlite` are komira's own storage drivers: "Services keep durable state in tables, such as job
  queues, sessions and deployment records" ([databases.md](databases.md)). A store is written once
  against the `Database` trait and its ten structured operations. Nothing outside tests imports
  `db_postgres` or `db_sqlite`. They appear only in test files and `test_deps` (calendar, chat, contacts,
  crm and secrets tests, and `src/tests/conformance/komira_db_conformance`).
  [release/UNPUBLISHED.md](../../release/UNPUBLISHED.md) lists both as unpublished.
- **No database source anywhere.** `git grep` finds no `read_sql` or `read_database` in `src/`,
  `python/` or `node/`, and the plan has no database scan kind.
- **No MySQL code.** `git grep -i mysql` finds only comments (LIKE semantics), a parser refusal of
  MySQL's `LIMIT m, n`, and the catalogue question.
- **The workaround** is the database's own Python driver. Rank 90
  (`python/docs/tasks/90-keep-history-changing-rows/example.py`) builds the history rows with komira,
  takes them with `to_arrow().to_pylist()`, and inserts them with `sqlite3`. Its page says komira
  "cannot read the history table back from the database (komira-ai/komira#2334)".
- **`to_sql`** is a verb of the frame ([database_table_write.md](database_table_write.md)); it is no longer refused at attribute lookup.

What the existing drivers give a database source:

| part | where | reusable as it is? |
|---|---|---|
| libsqlite3, built from the pinned amalgamation, every symbol renamed `komira_sqlite3_*` | `third_party/sqlite/BUCK`, `//third_party/sqlite:sqlite3` | yes |
| the SQLite FFI boundary: open, prepare, step, finalize, typed column reads | `src/db_sqlite/src/db_sqlite/ffi.mojo` | partly. It declares no `SQLITE_OPEN_READONLY`, no `column_double` and no `column_decltype`, and the driver opens `READWRITE \| CREATE` (`sqlite_driver.mojo`), so a missing file is created |
| SQLite row decoding | `src/db_sqlite/src/db_sqlite/sqlite_driver.mojo` (`_render_cell`) | no. A float arrives as SQLite's text rendering, and a 16-byte BLOB is read as a UUID |
| Postgres connection: TCP on a reactor, SSLRequest, TLS over s2n, SCRAM-SHA-256 | `src/db_postgres/wire/connection.mojo`, `pg_tls.mojo`, `scram.mojo` | yes, with two changes: `verify_cert` defaults to `False`, and a server that refuses TLS can be reached only under the client's `prefer` and `disable` modes, which the source does not take |
| Postgres framing: `PgReadFrame`, the poll-shaped `PgQueryOp` | `src/db_postgres/wire/pg_query_op.mojo` | yes |
| Postgres values: ten OIDs (bool, bytea, int4, int8, text, varchar, jsonb, uuid, timestamptz, text[]) | `src/db_postgres/wire/pg_types.mojo`, `pg_binary.mojo` | partly. Results are fully buffered in a `List[PgRow]`; there is no COPY, no float, numeric, date, timestamp or int2 decoder, and an unknown OID reads as its raw binary bytes tagged as text |
| scan kinds, splits and the pushdown gate | `src/scan_source`, `src/scan_resolver` | yes: a database reader is one more scan kind |
| named credentials, the session's secret store, `CredentialConsumer` | `src/secret_store`, `src/secret_registry`, `src/so/credential_store.mojo` | yes |

## Which engines first, and why

**SQLite, then Postgres, then MySQL.**

1. **SQLite first.** It needs no server and no password, so a test builds its database file in the
   test's scratch directory and every test is hermetic. The library is already pinned and linked
   (`//third_party/sqlite:sqlite3`). Its slices alone move rank 91 to `works`, and ranks 20, 86 and 87
   to `partial`. It also proves the parts every engine shares (the scan kind, the type-mapping refusals,
   the connection-string parsing, the readers) on the cheapest engine.
2. **Postgres second.** It is the most-asked server engine in the catalogue's questions *(inferred from
   the ranks 22, 87 and 89 pages, which show Postgres as the second driver)*, and a large part of its
   client exists: connect, TLS, SCRAM and framing. What is missing is COPY, the binary decoders and
   streaming.
3. **MySQL third.** Nothing exists: a new client for the MySQL protocol, a new authentication method
   and a new TLS handshake. It is the most work for the same catalogue ranks, so it comes after the
   shared parts are proven twice.

## How does each engine read?

### What is Mojo and what is foreign

All three clients are linked into `libkomira.so`; no SDK carries any of them.

| engine | client | foreign code | FFI boundary |
|---|---|---|---|
| SQLite | the SQLite library, called through FFI | `libsqlite3` (C), pinned and prefixed | `src/db_sqlite/src/db_sqlite/ffi.mojo`, the module that owns the library. The new read functions go there and in `sqlite_driver.mojo`, behind a pointer-free reader (rule M9) |
| Postgres | komira's own frontend/backend protocol v3 client, in Mojo | none new. TLS is s2n-tls and libcrypto is AWS-LC, through `http_core`'s existing boundary | unchanged: `http_core.tls.s2n_shim` |
| MySQL | a new client for the MySQL client/server protocol, in Mojo | none new. TLS and SHA-256 as for Postgres | unchanged |

### SQLite: through the library, not the file

**Decision: read through `libsqlite3`, never by parsing the file.** The file format is documented and
stable ([fileformat2](https://www.sqlite.org/fileformat2.html)), but a reader of committed data must
also read the `-wal` file: "the reader checks the WAL for page P first and uses the last valid committed
frame". A file separated from its WAL "might be lost, or ... corrupted"
([wal.html](https://www.sqlite.org/wal.html)). Reading the file directly means writing a second SQLite
for WAL frames, checksums, locks and the b-tree, and it would read a database that another process is
writing without SQLite's locks *(inferred)*. The library does all of that, and it is already in the
build.

What changes in `db_sqlite` (**PROPOSED**; rule M9 keeps the FFI there):

- A read-only open: `SQLITE_OPEN_READONLY`, never `SQLITE_OPEN_URI` and never `CREATE`, so SQLite never
  parses the path as a URI; a path that starts with `file:` is refused with `DATABASE_LOCATION_REFUSED`.
  `SQLITE_OPEN_READONLY` is new in `ffi.mojo`. A missing file is `STORAGE_NOT_FOUND`, not a new empty
  database.
- A WAL database opened read-only still needs its `-shm` file, readable or creatable: SQLite reads a WAL
  database read-only only when the `-shm` and `-wal` files exist or the directory is writable
  ([wal.html](https://www.sqlite.org/wal.html)). When neither holds, the open fails, and komira raises
  `STORAGE_ACCESS_DENIED`, naming the `-shm` file and that the directory is read-only. komira does not
  fall back to the `immutable` URI parameter, which would read a database another process may be
  writing as if it never changed.
- `sqlite3_column_double` and `sqlite3_column_decltype`, declared in `ffi.mojo` with `# SAFETY:` comments.
  The declared type selects the column's type ([Column types](#column-types)), and the storage class of
  each value is checked against it.
- A pointer-free `SqliteTableReader`: open, prepare one `SELECT`, step a batch of rows into Arrow
  column builders, finalize. It never exposes a statement handle (rule M1).
- The existing driver keeps its 16-byte-BLOB-as-UUID rule, because its stores depend on it. The reader
  does not share `_render_cell`.

The reader runs synchronously on a worker thread. A scan split is a blocking read, as a local file
read is today *(inferred from `db_sqlite` ignoring the reactor)*.

### Postgres: the wire protocol, `COPY ... TO STDOUT (FORMAT binary)`

**Decision: one statement per split, `COPY (SELECT <columns> FROM <table> [WHERE <pushed>] [LIMIT n]) TO
STDOUT (FORMAT binary)`, over komira's own client.** This is DuckDB's default, `pg_use_binary_copy = true`
([DuckDB 1.4 postgres extension](https://duckdb.org/docs/1.4/core_extensions/postgres)) *(to confirm for
1.5.6)*.

- **Why COPY and not a portal with a row limit.** A COPY answer is a `CopyOutResponse`, then "zero or more
  CopyData messages (always one per row), followed by CopyDone"
  ([protocol-flow](https://www.postgresql.org/docs/current/protocol-flow.html)). One row per message is
  the shape a streaming reader wants: the reader fills an Arrow batch and hands it on without holding
  the result. The existing client buffers every result in a `List[PgRow]`, which a table read cannot
  afford. A portal (`Execute` with a row limit, then `PortalSuspended`) also streams, but costs a round
  trip per batch, and its primitives exist but are unused.
- **Why binary and not text.** The binary format is the type's `*send` encoding: integers and floats are
  fixed-width big-endian, a date is a count of days from the Postgres epoch, a timestamp a count of
  microseconds from it, a numeric is base-10000 digits
  ([sql-copy](https://www.postgresql.org/docs/current/sql-copy.html)). Text output depends on session
  settings (`DateStyle`, `IntervalStyle`, `extra_float_digits`, `bytea_output`) that a server or role can
  change, so parsing text would have to pin each of them *(inferred)*. Binary values need no locale and
  decode in place.
- **The framing komira checks.** The 11-byte signature `PGCOPY\n\377\r\n\0`; the 32-bit flags word,
  where an unknown bit in 16 to 31 is refused (`DATABASE_PROTOCOL_UNSUPPORTED`) and bits 0 to 15 are
  ignored, as the specification says; the header extension skipped by its length; per tuple a 16-bit
  field count equal to the projected column count; per field a 32-bit length, `-1` for NULL; the
  trailer `-1`. Any other byte is `STORAGE_MALFORMED`.
- **What the client gains** (**EXISTS**, slice 5, in `db_postgres/wire`, the package that owns the protocol):
  `CopyOutResponse`, `CopyData` and `CopyDone` handling in a poll-shaped `PgCopyOutOp`; binary decoders
  for int2, float4, float8, numeric, date, time, timestamp and bpchar beside the existing ones; a
  per-column check that every OID in the answer is mapped before the first row is decoded.
- **Authentication.** SCRAM-SHA-256, which the client has, and the default of current Postgres
  servers' `password_encryption` setting *(inferred from the Postgres documentation)*. MD5 and
  cleartext password requests are refused by name (`DATABASE_AUTH_METHOD_UNSUPPORTED`, naming the
  method) in the first slices. [Questions for the owner](#questions-for-the-owner) asks about cleartext
  over TLS, which token-based cloud logins use.
- **TLS.** Verified TLS by default: encrypt, and check the chain and the host name. The connection
  string's `sslmode` query parameter, libpq's own name, may say `verify-full` (the default) or
  `require` (encrypt without checking, which every message then names); every other value, and
  plaintext, is refused (`DATABASE_LOCATION_REFUSED` for the value, `DATABASE_TLS_REQUIRED` for a
  server that refuses TLS), as `pg_reactor_connect` refuses plaintext under those two modes. The
  client's `prefer` and `disable` modes are not taken from a connection string. The existing client's
  `verify_cert = False` default is not used by the source. A Unix-domain socket host is refused with the
  other connection-string shapes komira does not read (`DATABASE_LOCATION_REFUSED`).

### MySQL: the client/server protocol, text resultset

**Decision: a new Mojo package, `mysql_wire`, speaking the MySQL client/server protocol: the v10 handshake,
the TLS upgrade, `caching_sha2_password`, and `COM_QUERY` with its text resultset.**

- **Why the text resultset for the rows.** `COM_QUERY` answers with column definitions and then one row
  per packet (the MySQL server source documentation's page on the binary resultset,
  `page_protocol_binary_resultset`, describes both). The binary resultset needs `COM_STMT_PREPARE`
  first, a round trip per statement, and a server-side statement to close *(inferred)*. The reader still
  uses `COM_STMT_PREPARE` once, to learn a query's columns without running it, and closes the
  statement; the rows are always read with `COM_QUERY`. MySQL's text forms are fixed by the column type,
  not by a locale: a `DECIMAL` arrives as its exact digits, a `DATE` as `YYYY-MM-DD`, a `DATETIME` as
  `YYYY-MM-DD hh:mm:ss[.ffffff]` *(inferred from the MySQL type documentation)*. A decimal read from text
  is exact, which the DECIMAL mapping needs. The binary protocol is a later, internal choice that
  changes no answer.
- **Authentication.** `caching_sha2_password`, MySQL's default. Its full authentication needs "either a
  secure connection or an unencrypted connection that supports password exchange using an RSA key pair"
  (MySQL 8.4 Reference Manual, "Caching SHA-2 Pluggable Authentication"). komira always uses TLS for it
  and never the RSA exchange. `mysql_native_password` and every other plugin are refused by name
  (`DATABASE_AUTH_METHOD_UNSUPPORTED`) in the first MySQL slice.
- **TLS.** Verified TLS, always, in the first MySQL slice: a `mysql://` string takes no query parameter
  (`DATABASE_LOCATION_REFUSED` names the one given), and plaintext is refused (`DATABASE_TLS_REQUIRED`).
- **No snapshot sharing.** MySQL has no exported snapshot, so a consistent read is one connection
  ([Snapshots](#one-snapshot-per-scan)).

## Connection strings and credentials

Every rule of [credentials_and_writes.md](credentials_and_writes.md) applies unchanged: the plan carries
a location and a credential's name, never a value. The connection string is how a user names both, and
the owner's condition for accepting it is that "the parsing has to be done in the Python SDK. The
logical plan shouldn't support this kind of arbirary strings."

**The strings komira reads** are the ones pandas and polars document *(to confirm against pandas 3.0.6
and polars 1.44.2)*:

| string | documented by | parsed into |
|---|---|---|
| `sqlite:///<path>` (relative), `sqlite:////<absolute path>` | pandas' `con` (`pandas.read_sql`: "a str" that SQLAlchemy reads as a database URL) | engine `sqlite`, `path`; no credential. The path is resolved against the working directory when the reader is called, as the file readers resolve theirs |
| `sqlite://<path>` | polars' `read_database_uri` (its API reference page lists `sqlite://path`) | the same |
| `postgresql://<user>:<password>@<host>[:<port>]/<database>[?sslmode=...]`, also `postgres://` and SQLAlchemy's `postgresql+<driver>://` | pandas' `con` (an SQLAlchemy URL); polars' `read_database_uri` (`postgresql://<username>:<password>@<server>:<port>/<database>`) | engine `postgres`, `host`, `port` (default 5432), `database`, the TLS mode, and the password under a generated credential name. The `+<driver>` part is ignored: komira reads through its own driver |
| `mysql://<user>:<password>@<host>[:<port>]/<database>`, also `mysql+<driver>://` | the same two | engine `mysql`, `host`, `port` (default 3306), `database`, and the password under a generated credential name |

- **Components are percent-decoded** as URL components before the checks below, so a password holding
  `@` or `/` is read; a decoded `host` or `database` holding `@`, `/`, `?`, `#`, `=` or a space is refused.
- **The SDK parses, the plan carries typed fields.** The plan holds the engine (as the scan kind), `host`,
  `port`, `database` or `path`, the TLS mode and the credential's name, and nothing else of the string
  ([What must always hold](#what-must-always-hold)).
- **The password goes through the credential calls.** The user and password become a credential of the
  password kind under a generated name: `uri.` and the first 16 hex digits of the SHA-256 of
  `<scheme>://<user>@<host>:<port>/<database>`, so the name says nothing of the password. The SDK sends
  the value through `komira_credential_add`, `komira_credential_set` and `komira_credential_seal` before
  it builds the plan, and the plan's `access.credential` is that name. A second string with the same
  name and another password replaces the value at a new generation, as
  [decision 5](credentials_and_writes.md#5-who-binds-credential-names-to-values) rules.
- **The C ABI rows.** One new credential kind row, `KOMIRA_CRED_PASSWORD = 9`, with two new fields,
  `KOMIRA_FIELD_USER = 14` and `KOMIRA_FIELD_PASSWORD = 15`, the next free numbers after
  [decision 8](credentials_and_writes.md#8-the-c-abi)'s, raising the ABI minor. These are ABI constants,
  not SDK names. The user name travels with the password inside the credential, so the plan names no
  database role.
- **What is refused, by name, before the library is called:**
  - a scheme komira does not read (`duckdb://`, `mssql://`, `oracle://`, `file:`), or a string that is
    not a URL (a libpq `key=value` string): `DATABASE_LOCATION_REFUSED`;
  - a query parameter other than `sslmode` on `postgresql://`, any query parameter on `mysql://` or
    `sqlite://`, and an `sslmode` other than `verify-full` or `require`: `DATABASE_LOCATION_REFUSED`,
    naming the parameter (on `postgresql://` by its position, never its text, which may be a
    password pasted in the wrong place), never ignored;
  - a server string with no password: `CREDENTIAL_UNBOUND`. komira reads no `~/.pgpass` and no
    environment;
  - a host that is a Unix-domain socket path, or a SQLite path that starts with `file:`:
    `DATABASE_LOCATION_REFUSED`;
  - another library's connection object: `UnsupportedOperation`, for example
    `read_sql(con=<sqlite3.Connection>) reads through komira's own driver: pass con="sqlite:///<path>"`.
- **No message quotes the string.** A message names the location (`postgres://<host>:<port>/<database>`)
  and the generated credential name, never the user, the password or the string as written.
- **No environment variable.** komira reads no `PGPASSWORD`, `PGHOST`, `PGUSER`, `PGDATABASE`,
  `PGSSLMODE`, `MYSQL_PWD`, `MYSQL_HOST` or `DATABASE_URL`, though libpq and DuckDB read several of
  them. Rule S2 allows provider-standard credentials (`AWS_*`, `GOOGLE_*`) and these are not provider
  credentials.
- **The value reaches the client only inside a reveal.** The Postgres and MySQL readers implement
  `CredentialConsumer` (`src/secret_registry/credential_consumer.mojo`, **EXISTS**): the password is a
  `Span` that lives for one SCRAM or SHA-256 exchange and is wiped after. `PgConfig.password: String`
  is not used by the reader.
- **Messages.** The grammar of [decision 11](credentials_and_writes.md#11-error-shapes), with a database
  location:
  `<CODE>: <operation> <location> [table=<t>] [column=<c>] [sqlstate=<s>] [tls=<mode>] [credential=<name>]`,
  where `<location>` is `sqlite:<path>`, `postgres://<host>:<port>/<database>` or
  `mysql://<host>:<port>/<database>`. For example
  `execute: DATABASE_AUTH_FAILED: connect postgres://db.example.com:5432/crm sqlstate=28P01 credential=uri.3f9a0c1d2b7e4a51`.
  A message never holds a password, a user name, a server's own error text (it can quote values), or a
  row.
- **Identity.** The identity of a read, for caches, is `(engine, host, port, database, credential
  name, credential generation, TLS mode)` plus the table or query, its params and the partition fields. Two reads that differ in any part
  are two reads ([decision 6](credentials_and_writes.md#6-identity-and-caches)).
- **On a job manager**, a plan's credential name resolves through the customer's secret store, and the
  endpoint allow-list of [decision 5](credentials_and_writes.md#5-who-binds-credential-names-to-values)
  applies to `host:port`. A generated `uri.` name has no row there unless the deployment made one, so
  admission refuses it with `CREDENTIAL_UNBOUND`. How a job-manager user names a stored database
  credential from a frame is left to the job manager's design.

## Python surface

Each skin mirrors its own library's names and arguments, and refuses an argument it cannot honour with
`UnsupportedOperation` naming the reader, the argument and the spelling that works
([dataframe_surface.md §6](dataframe_surface.md#6-how-a-skin-refuses)). No name is invented: the reader
names and argument names are pandas' and polars'. Every reader takes `session=` as a keyword, as the
file readers do, and returns a lazy frame.

### The pandas-shaped skin: `read_sql`, `read_sql_query`, `read_sql_table`

The signatures are pandas', in pandas' order (the API reference pages `pandas.read_sql`,
`pandas.read_sql_query` and `pandas.read_sql_table`) *(read from the current pandas documentation; to
confirm against 3.0.6)*:

```python
komira.read_sql(sql, con, index_col=None, coerce_float=True, params=None, parse_dates=None,
                columns=None, chunksize=None, dtype_backend=<no_default>, dtype=None, *, session=None)
komira.read_sql_query(sql, con, index_col=None, coerce_float=True, params=None, parse_dates=None,
                      chunksize=None, dtype=None, dtype_backend=<no_default>, *, session=None)
komira.read_sql_table(table_name, con, schema=None, index_col=None, coerce_float=True,
                      parse_dates=None, columns=None, chunksize=None, dtype_backend=<no_default>,
                      *, session=None)
```

| argument | komira |
|---|---|
| `con` | a connection string of [the table above](#connection-strings-and-credentials). Another library's connection object is refused by name |
| `sql` (`read_sql`) | pandas routes "a SQL query ... to `read_sql_query`, while a database table name will be routed to `read_sql_table`". komira does the same: a string that names a table of the database is a table read, anything else a query |
| `sql` (`read_sql_query`) | the database's own SQL, sent as it is: an opaque parameter of the source ([A query in the database's own SQL](#a-query-in-the-databases-own-sql)) |
| `table_name`, `schema`, `columns` | the table read, with `columns` as the pushed projection. `schema` is the Postgres schema (`public` when `None`); on SQLite and MySQL a `schema` other than `None` is refused: `read_sql_table(schema=...) is read on Postgres only; name the table without a schema`. `read_sql` with `columns` and a query is refused: `columns` applies to a table name only; select the columns in the query |
| `params` | on SQLite, a list or tuple of `int`, `float`, `str`, `bool`, `bytes`, `datetime.date` or `datetime.datetime`, written in the query text as SQLite's own `?` placeholders and bound by SQLite. On Postgres and MySQL, `params` other than `None` is refused with `UnsupportedOperation` naming the reader and saying to write the values into the query text: `COPY` and `COM_QUERY` take no parameters, and komira never scans or rewrites the text to substitute them. A `dict`, and `None` inside the list, are refused in the first slices. The values are plan parameters, not secrets |
| `coerce_float` | `True` (the default) reads a DECIMAL column as `float64`, which is what pandas gives for a driver's `decimal.Decimal` *(to confirm per driver)*; `False` keeps DECIMAL |
| `index_col` | refused unless `None`: komira frames have no index |
| `chunksize` | refused unless `None`, naming `materialize().to_reader()`, which reads the result in batches |
| `parse_dates`, `dtype` | refused unless `None` in the first slices: cast the column with `astype` |
| `dtype_backend` | refused unless left out: a frame's types are Arrow types until `to_pandas()` |

### The polars-shaped skin: `read_database`, `read_database_uri`

The signatures are polars' (the API reference pages `polars.read_database` and
`polars.read_database_uri`) *(to confirm against 1.44.2)*:

```python
kpl.read_database(query, connection, *, iter_batches=False, batch_size=None,
                  schema_overrides=None, infer_schema_length=100, execute_options=None, session=None)
kpl.read_database_uri(query, uri, *, partition_on=None, partition_range=None, partition_num=None,
                      protocol=None, engine=None, schema_overrides=None, execute_options=None,
                      pre_execution_query=None, session=None)
```

- **They return a `LazyFrame`.** The skin refuses polars' eager `read_*` names in favour of the lazy
  `scan_*` spelling, but polars has no lazy database reader, so there is no `scan_*` name to point at,
  and inventing `scan_database` would be a name polars does not have. These two names are served,
  lazily, as the one exception to the rule.
- `connection` and `uri` take the connection strings of [the table above](#connection-strings-and-credentials).
  polars documents `connection` as a connection object or a connection string *(to confirm)*; komira
  takes the string only.
- `query` is the database's own SQL, an opaque parameter of the source.
- `partition_on`, `partition_num` and `partition_range` split the read on an integer column into
  `partition_num` ranges over `partition_range` (or over the column's minimum and maximum, read first),
  as connectorx does *(to confirm against connectorx's documented split)*. The range only places the cut
  points: the first and last partitions are open-ended and the first also reads NULLs, so the rows are
  exactly one read's ([A query in the database's own SQL](#a-query-in-the-databases-own-sql)), range by
  range, so a query's `ORDER BY` holds within a range only. komira serves them on SQLite
  and Postgres, where every partition reads one snapshot, and refuses them on MySQL
  ([Snapshots](#one-snapshot-per-scan)). A list of queries as `query` is refused: each partition must be
  the same query.
- `schema_overrides` casts the named columns after the read.
- `iter_batches`, `batch_size`, `execute_options`, `protocol`, `engine`, `pre_execution_query` and an
  `infer_schema_length` other than the default are refused unless left at their defaults. komira
  reads typed columns, so it infers nothing.

### What the frame is

A reader builds a frame whose plan is one scan of a database kind ([The plan](#the-plan)), with the
credential's name in its `access` field, as the file readers build theirs. Every later verb adds to
that plan, and nothing is read until a terminal runs it.

- **The reader learns the columns when it is called,** so a missing table, an unmapped type or a refused
  login raises at the reader. It does so through the plan call, not a new C API call: it runs the scan
  with a row limit of 0 through `komira_plan_stream` and reads the schema of the empty Arrow stream
  *(a decision: the C API takes plans only)*. The connection that probe opens is closed with it.
- **A probe never runs a query for rows.** With a limit of 0 a query kind only describes the statement
  ([A query in the database's own SQL](#a-query-in-the-databases-own-sql)): Postgres `Describe`, MySQL
  `COM_STMT_PREPARE`, SQLite `sqlite3_prepare_v2`, and no `COPY`, `COM_QUERY` or `sqlite3_step`. No
  `LIMIT` is written into the text.
- `read_sql` probes `sql` as a table first; if that probe raises `DATABASE_TABLE_NOT_FOUND`, it probes
  the text as a query. No other call decides it.
- **The SDK keeps no password.** The parser hands the password to `komira_credential_set` and drops its
  reference. It never puts the string in an exception, a `repr`, the frame's attributes or a log
  record. The frame keeps only the credential name.
- **The frame's own verbs push down** where the answer is provably the same ([Pushdown](#pushdown)):
  `df[["a", "b"]]` and `lf.select(...)` narrow the projection, `df[df["x"] == 3]` and `lf.filter(...)`
  push a predicate, and `head(n)` pushes a row limit, all into a table read. A query read takes nothing
  pushed.
- Running the frame streams its batches through `komira_plan_stream`, and `to_pandas()`, `to_polars()`
  and `to_arrow()` behave as for any frame. The Python package gains no driver and no new dependency:
  the read runs in `libkomira.so`.

### Pushdown

The engine keeps the whole filter above every scan: a pushed predicate is a hint, and "the gate is a
capability to prune, not a promise of exactness" (`src/scan_resolver/scan_source_resolver.mojo`,
**EXISTS**). So a pushed predicate is correct only if the database keeps **every row komira would
keep**. Rows it keeps beyond those are removed above the scan, so the answer is the same with or
without the push. That one rule decides what is pushed.

A pushed predicate or limit can mean a row holding a refused value ([Column types](#column-types)) is
never read. The refusals apply to the rows the scan reads, so a frame whose filter excludes such a row
runs, and the same frame with pushdown off raises. That is the only way a push changes the outcome, and
the pushdown tests assert equal rows on tables with no refused value.

| piece | pushed when | rendered as |
|---|---|---|
| projection | always, into a table read | the column list of the `SELECT`, in the database's quoting (`"c"`, or `` `c` `` for MySQL) |
| `==`, `!=`, `<`, `<=`, `>`, `>=`, `isin`, `isna`, `notna`, `&` | the column is an integer, decimal, boolean, date or timestamp, and the value is of the column's type. On SQLite a date or timestamp column is not pushed until the oracle confirms which stored texts DuckDB accepts there ([SQLite types](#sqlite)) | a parameter or a literal of the column's type |
| the same on a text column | equality and `isin` always; ranges only on a Postgres `text` or `varchar` column under the `C` or `POSIX` collation, a MySQL column under a NO PAD binary collation (`utf8mb4_0900_bin`), or a SQLite comparison under `BINARY`. A Postgres `bpchar` column and every MySQL PAD SPACE collation (`utf8mb4_bin` among them) are never range-pushed: they compare `'a '` equal to `'a'` | as above |
| a float column, `\|` (or), string methods, function calls, casts | never in the first slices | stays above the scan |
| `head(n)` | the scan carries no filter at all and nothing between it and `head` needs an order | `LIMIT n` in the remote `SELECT`, through the execution-time `ScanRequest.limit` (**EXISTS**); the plan has no limit slot on a scan and gains none |
| sort, aggregates, joins | never | komira runs them |
| anything, into a query read | never | the query text is sent as it is |

- **Why text ranges need a byte-ordered collation.** komira compares strings by bytes, as DuckDB does. A
  database collation such as `en_US.UTF-8` or MySQL's `utf8mb4_0900_ai_ci` orders `'a' < 'B'`, so a
  pushed `name < 'b'` would drop `'B'`, a row komira keeps. Equality under a case-insensitive collation
  keeps more rows, never fewer, so it is safe *(inferred from the superset rule)*. A Postgres
  nondeterministic collation also only widens equality *(inferred)*. A PAD SPACE collation and
  Postgres's `bpchar` ignore trailing spaces, so a pushed `x > 'a'` there would drop `'a '`, which komira
  keeps; their equality only widens, and stays pushed.
- **Why floats wait.** NaN and `-0.0` compare differently across the three engines and komira *(inferred;
  not checked per engine)*. A float predicate stays above the scan until a slice measures them.
- **SQLite, as built (EXISTS, slice 4).** The engine hands the table kind the conjuncts its gate
  accepted; the kind (`db_source_sqlite`) offers its reader each conjunct that is a column against a
  literal of the column's type, or an `IN` list of such literals, on a BIGINT or VARCHAR column, and the
  reader (`db_sqlite`) writes the ones that are exact on the file:
  - an integer value on a column whose declared type gives it INTEGER affinity, as `"id" > ?1`;
  - a text value on a column with TEXT affinity (declared `CHAR`, `CLOB` or `TEXT`), written with an
    explicit `COLLATE BINARY`, as `"name" COLLATE BINARY < ?1`. The explicit collation takes precedence
    over the column's own (`NOCASE`, `RTRIM`, or one komira's connection does not have), so the
    comparison is the byte order komira uses whatever the column declares, and no collation is learned
    or carried in the plan. A text range is written only when the file's text is UTF-8
    (`PRAGMA encoding`): `BINARY` compares the stored bytes, and UTF-16 bytes sort differently from
    UTF-8 bytes. Equality, `!=` and `isin` are written in any encoding.
  - nothing into a view or a virtual table (a column's affinity and comparisons there need not be its
    declared type's), no more than 64 conditions, and no more than 999 bound values.

  A VARCHAR column whose declared type has none of those words (`JSON`) has NUMERIC affinity
  in SQLite, which would turn a bound `'5'` into the number 5, so it takes nothing. `isna`, `notna` and
  `|` do not reach the kind: the engine's comparison gate passes neither a unary test nor an `OR`. The
  limit of `head(n)` is written as `LIMIT n` only when the request carries no predicate.
- **MySQL, as built (EXISTS, slice 10).** The table kind (`db_source_mysql`) writes into its remote
  `SELECT` each conjunct its gate accepted that is a column against a literal of the column's type, or an
  `IN` list of such literals: an integer on an integer column of any width, signed or not; an integer or
  decimal on a DECIMAL column; a bool on a BOOLEAN column (as `1` or `0`); a date on a DATE column
  (`DATE '…'`); a timestamp on a DATETIME or TIMESTAMP column (`TIMESTAMP '…'`); a string on a text
  column. On a text column equality and `isin` are written under every collation, and `!=` and the
  ranges only under `utf8mb4_0900_bin`, the NO PAD binary collation. The kind reads each column's
  collation from `information_schema.COLUMNS` when it opens the scan, inside the read's snapshot, so the
  collation is never a plan param and cannot be stale. Nothing is written on a float or binary column,
  nor for a NULL or float literal. `head(n)` is `LIMIT n` only when the request carries no predicate,
  and a query read takes nothing pushed.
- **How a pushed value is written.** SQLite takes bind parameters (`?1`, `?2`). Postgres cannot: a
  `COPY (<query>)` takes no bind parameters *(inferred from the `COPY` reference, which accepts a query
  but names no parameters)*, and MySQL's `COM_QUERY` has none. So for those two komira renders each
  value as a literal of the column's type: integers and decimals as digits, dates and timestamps
  quoted from their canonical form with an explicit cast (`DATE '…'`), strings quoted with `'` doubled.
  komira sets the session so that this one rule is the whole escaping: `standard_conforming_strings = on`
  on Postgres and `sql_mode` with `NO_BACKSLASH_ESCAPES` on MySQL *(a decision: a fixed session
  setting instead of an escaper per server configuration)*.

### A query in the database's own SQL

`read_sql_query`, `read_sql` with a query, and `kpl.read_database` and `read_database_uri` send the
user's text to the database as it is. komira never parses or rewrites it, pushes nothing into it, and
reads it in one split. The text is an opaque parameter of the source in the plan: it is SQL for the
database, not komira SQL, and the job manager never parses it. The one change komira makes to it is for
`partition_on` ([Parallel reads](#parallel-reads)): each partition reads
`SELECT * FROM (<sql>\n) AS p WHERE <condition>`, with the text inside the parentheses unchanged and
followed by a newline, so a trailing line comment in it cannot swallow the parenthesis. The first
partition's condition is `<column> < <cut 1> OR <column> IS NULL`, a middle one's
`<column> >= <cut i> AND <column> < <cut i+1>`, and the last one's `<column> >= <cut n-1>`. The
partitions have no outer bound, so a row outside a minimum and maximum read earlier is still read
once, and a NULL is read once: the partitions together are exactly the query's rows.

- Postgres runs it as `COPY (<sql>) TO STDOUT (FORMAT binary)` inside the scan's
  `BEGIN ISOLATION LEVEL REPEATABLE READ READ ONLY` transaction. Postgres accepts a data-changing
  statement with `RETURNING` in `COPY (...)`, so it is the read-only transaction, not `COPY`, that refuses
  a write (SQLSTATE `25006`, `DATABASE_SERVER_ERROR`).
- MySQL runs it with `COM_QUERY` inside a read-only transaction (`START TRANSACTION READ ONLY`), so a
  statement that writes is refused by MySQL. More than one result set is refused by name
  (`DATABASE_QUERY_NOT_ONE_RESULT`).
- SQLite runs it through `sqlite3_prepare_v2` on a read-only connection. A statement that writes fails
  there; text after the first statement is refused (`DATABASE_QUERY_NOT_ONE_RESULT`).
- The reader learns the result's columns without reading rows: Postgres `Describe` of a prepared
  statement, MySQL `COM_STMT_PREPARE`'s column definitions *(then closed)*, SQLite `sqlite3_column_count`
  and `column_decltype` after prepare. A SQLite expression column has no declared type, and DuckDB maps a
  column with no declared type to BLOB *(the documented mapping; to confirm for a query)*. komira does the
  same, and the user casts in the query.

## Column types

The DuckDB answers in these tables were first read from DuckDB's documentation. The SQLite table is
compared with the pinned DuckDB's `sqlite` extension (slice 2, `komira_sqlite_scan_conformance`), and
the Postgres table with its `postgres` extension against the pinned PostgreSQL server (slice 8,
`db_source_postgres_integration`), and the MySQL table with its `mysql` extension against the pinned
MySQL server (slice 11, `db_source_mysql_integration`) ([Tests](#how-is-it-tested)).

A column's type is fixed when the reader is called, from the database's declared type. The tables below
are DuckDB's documented mappings where DuckDB documents one, so that the same table gives the same
answer as DuckDB's reader of it. **Every type not in a table is refused with `DATABASE_TYPE_UNSUPPORTED`**,
naming the column and the database's own type name:

```text
bind: DATABASE_TYPE_UNSUPPORTED: column 'location' of public.stores at postgres://db.example.com:5432/crm has Postgres type 'point', which komira does not read; select a cast of it in read_sql_query
```

A value the mapped type cannot hold is refused when it is read, with `DATABASE_VALUE_UNREPRESENTABLE`,
naming the column and the reason, never the value.

### SQLite

From the declared type, by DuckDB's rules
([DuckDB sqlite extension](https://duckdb.org/docs/1.4/core_extensions/sqlite)), compared with the pinned DuckDB 1.5.6's extension by `komira_sqlite_scan_conformance`:

| declared type contains | komira type |
|---|---|
| `INT` | BIGINT |
| `CHAR`, `CLOB` or `TEXT` | VARCHAR |
| `BLOB`, or no declared type | BLOB |
| `REAL`, `FLOA`, `DOUB`, `DEC` or `NUM` | DOUBLE |
| `DATE` (and not `TIME`) | DATE |
| `TIME` | TIMESTAMP |
| `BOOL` | BOOLEAN |
| anything else | VARCHAR |

- A column declared `BOOLEAN` (any declared type containing `BOOL`) reads as BOOLEAN, as Spark reads it (the
  SQLite JDBC driver reports `Types.BOOLEAN`) and polars does. SQLite has no boolean storage class and stores a
  boolean as the integer 0 or 1, so 0 reads as false, 1 as true and NULL as null. Any other integer is refused
  with `DATABASE_VALUE_UNREPRESENTABLE`, and any other storage class (a text such as `'true'`) with
  `DATABASE_VALUE_TYPE_MISMATCH`; both name the column and the row (`row=<n>`, counted from 1 over the read),
  never the value. This row departs from DuckDB, whose `sqlite_scanner` gives such a column no boolean type:
  `komira_sqlite_scan_conformance` takes DuckDB's values of it through a `CAST(... AS BOOLEAN)`.
- SQLite stores each value with its own storage class, so a value can disagree with its column. DuckDB
  raises `Mismatch Type Error: Invalid type in column "i": column was declared as integer, found "hello"
  of type "text" instead.` komira refuses the same value by name, `DATABASE_VALUE_TYPE_MISMATCH`, naming
  the column, its declared type and the storage class found, never the value.
- DuckDB's `sqlite_all_varchar` setting, which reads every column as VARCHAR, is not served; a query can
  cast instead, in the frame: a column the SQLite text computes, a `CAST` included, has no declared type and reads as BLOB.
- Which text DuckDB accepts for a DATE or TIMESTAMP column, and whether it accepts an integer there, is
  *to confirm*; komira takes DuckDB's answer once the oracle has the extension ([Tests](#how-is-it-tested)).

### Postgres

Compared with DuckDB 1.5.6's `postgres` extension over PostgreSQL 17 by `db_source_postgres_integration`:
the type of every row, and every value of a table holding each row's limits, special values, NULLs and
empty values.

| Postgres type (OID) | komira type |
|---|---|
| `boolean` (16) | BOOLEAN |
| `smallint` (21), `integer` (23), `bigint` (20) | SMALLINT, INTEGER, BIGINT |
| `real` (700), `double precision` (701) | FLOAT, DOUBLE |
| `numeric(p, s)` (1700), p ≤ 38 | DECIMAL(p, s) |
| `numeric` with no precision, or p > 38 | DOUBLE, as DuckDB reads it |
| `text` (25), `varchar` (1043), `bpchar` (1042), `name` (19) | VARCHAR; a `bpchar` (`char(n)`) value without its trailing spaces, as DuckDB reads it |
| `bytea` (17) | BLOB |
| `date` (1082) | DATE |
| `time` (1083) | TIME |
| `timestamp` (1114) | TIMESTAMP |
| `timestamptz` (1184) | TIMESTAMP WITH TIME ZONE, as UTC microseconds |

Refused by name: `uuid` (komira has no UUID type: [query_semantics_types.md](query_semantics_types.md)),
`json` and `jsonb` (komira has no JSON type), `interval`, `timetz`, `money`, every array type, enum types, composite types, range types, `inet`,
`cidr`, `macaddr`, `bit`, `varbit`, `xml`, `tsvector`, `tsquery`, `oid`, and every extension type
(`hstore`, `geometry`). DuckDB 1.5.6's `postgres` extension reads every one of the built-in ones: `uuid`
as UUID, `interval` as INTERVAL, `timetz` as TIME WITH TIME ZONE, an array as a LIST, an enum as ENUM, a
composite as STRUCT, `oid` as UINTEGER, and the others as VARCHAR. Each is a parity gap until komira has
the type, never a silently different answer.

Values refused at read with `DATABASE_VALUE_UNREPRESENTABLE`:

- `infinity` and `-infinity` in a `date`, `timestamp` or `timestamptz` column, by the existing ruling
  that "a reader or cast that meets the text `infinity` for a DATE or TIMESTAMP column raises by name"
  ([query_semantics.md](query_semantics.md) §12.3, a REPRESENTATION DEPARTURE). DuckDB reads them as its
  own infinite values.
- `NaN`, `Infinity` and `-Infinity` in a `numeric` column read as DECIMAL (DuckDB reads a NaN there as
  NULL); in a `numeric` read as DOUBLE they are the float values, as DuckDB reads them.
- A date or timestamp outside DuckDB's range (§12.4). DuckDB reads a timestamp past the end of its range
  as another instant (`294270-01-01` as `290286-12-14 (BC) 15:58:10.448384`).

### MySQL

From `information_schema` for a table and from the column definition's type and flags for a query.
Compared with DuckDB 1.5.6's `mysql` extension over MySQL 9.7 by `db_source_mysql_integration`: the type
of every row, and every value of a table holding each row's limits, NULLs and empty values, with
DuckDB's settings at their defaults (its own filter pushdown off where the test compares a filter's rows).

| MySQL type | komira type |
|---|---|
| `TINYINT(1)`, `BIT(1)` | BOOLEAN (DuckDB's `mysql_tinyint1_as_boolean` and `mysql_bit1_as_boolean`, both default `true`) |
| `TINYINT`, `SMALLINT`, `MEDIUMINT`, `INT`, `BIGINT` | TINYINT, SMALLINT, INTEGER, INTEGER, BIGINT |
| the same `UNSIGNED` | UTINYINT, USMALLINT, UINTEGER, UINTEGER, UBIGINT. A UBIGINT mixed with a signed integer in an expression is refused by the existing ruling ([query_semantics_types.md](query_semantics_types.md) §8.18) |
| `FLOAT`, `DOUBLE` | FLOAT, DOUBLE. A table's `FLOAT` column is selected as `CAST(... AS DOUBLE)`: the text resultset writes a `FLOAT` rounded to 6 significant digits and a `DOUBLE` whole, and DuckDB, which reads the binary resultset, gets every bit. A `FLOAT` in a query's result is refused (below) |
| `DECIMAL(p, s)`, p ≤ 38 | DECIMAL(p, s) |
| `CHAR`, `VARCHAR`, `TINYTEXT` to `LONGTEXT` | VARCHAR |
| `BINARY`, `VARBINARY`, `TINYBLOB` to `LONGBLOB` | BLOB |
| `DATE` | DATE |
| `DATETIME` | TIMESTAMP |
| `TIMESTAMP` | TIMESTAMP, as DuckDB types it, read with the session time zone set to `+00:00`, so its value is the UTC time. DuckDB reads it in its `mysql_session_time_zone`, the server's own zone by default: the two agree when that zone is UTC |
| `YEAR` | INTEGER |

Refused by name: `JSON`, `DECIMAL` with p > 38, `TIME`, `BIT(n)` for n > 1, `ENUM`, `SET`, the spatial
types, and a `FLOAT` in a query's result (the query's text is never rewritten to widen it; the message
says to cast it to `DOUBLE` in the query). DuckDB 1.5.6's `mysql` extension reads every one of them:
`JSON`, `ENUM`, `SET` and `TIME` (its `mysql_time_as_time` defaults to `false`) as VARCHAR, a `DECIMAL`
with p > 38 as DOUBLE, `BIT(n)` and the spatial types as BLOB, and a query's `FLOAT` as FLOAT. Each is a
parity gap until komira has the type, never a silently different answer.

Values refused at read with `DATABASE_VALUE_UNREPRESENTABLE`:

- A zero date (year, month and day all zero) in a `DATE`, `DATETIME` or `TIMESTAMP` column, which DuckDB
  reads as NULL.
- An incomplete date (month or day zero), which DuckDB refuses too (`Conversion Error: Date out of
  range`), and reads as NULL only with `mysql_incomplete_dates_as_nulls`, default `false`.
- A `TINYINT(1)` value other than 0 or 1, which DuckDB reads as `true`.

## The plan

### A new source is a scan kind, not a new arm

A database read is a `WireScanBinding` of a new kind, registered outside core, as
[optimized_plan_sources.md](optimized_plan_sources.md) §15.1.1 requires ("A source stays a scan kind,
registered outside core with no core edit"). No arm is added to `WireScanSource`.

| kind | params (tag) | access |
|---|---|---|
| `komira.sqlite.table` | `path` (STR), `table` (STR) | none: a local file |
| `komira.sqlite.query` | `path` (STR), `query` (STR), `arg.<i>` (typed, one per `params` value) | none |
| `komira.postgres.table` | `host` (STR), `port` (I64), `database` (STR), `tls` (STR), `schema` (STR), `table` (STR) | `WireScanBinding.access` |
| `komira.postgres.query` | `host`, `port`, `database`, `tls`, `query` (STR) | `WireScanBinding.access` |
| `komira.mysql.table` | `host`, `port`, `database`, `tls`, `table` (STR) | `WireScanBinding.access` |
| `komira.mysql.query` | `host`, `port`, `database`, `tls`, `query` (STR) | `WireScanBinding.access` |
| any of the six, with `partition_on` | adds `partition_column` (STR), `partition_lo` (I64), `partition_hi` (I64), `partition_num` (I64); `partition_lo` and `partition_hi` place the interior cut points and are not bounds | as the kind |

- **EXISTS** for `komira.sqlite.query` (slice 3): `partition_column` and `partition_num` (at least 1)
  come together, `partition_lo` and `partition_hi` (`lo <= hi`) come together and only with them, and
  each missing companion, wrong type or bad value is refused by name (`DATABASE_LOCATION_REFUSED`).
  `komira.sqlite.table` defines none of them: komira's readers take `partition_on` only with a
  query. Without `partition_lo` and `partition_hi`, the column's MIN and MAX are read at execution,
  inside the read's snapshot, and a NULL or non-integer one reads the query in one range.
- **EXISTS** for `komira.postgres.query` (slice 7): the same four params under the same rules and
  messages; `komira.postgres.table` defines none of them, and its `ctid` splits need no params.

- **The kind names and param keys are wire names**, permanent once a release emits them
  ([optimized_plan_sources.md](optimized_plan_sources.md) §15.11), not SDK names. Every param is in
  identity. A later option is a new optional key.
- **Every param is typed and none is a connection string.** `tls` holds `verify-full` or `require`;
  `host` and `database` are refused on decode when they hold `@`, `/`, `?`, `#`, `=`, a space or a
  scheme; `path` is refused when it starts with `file:`. `query` is the database's SQL, the one opaque
  text param, never parsed by komira ([What must always hold](#what-must-always-hold)).
- **`access` is a new optional field, `WireScanBinding.access = 17` (`WireSourceAccess`), EXISTS** (slice 6),
  proposed by the credentials design. It holds only the credential
  name; the Postgres kinds set it, and an optimized plan refuses a scan that carries one
  (`OPTIMIZED_FIELD_UNSUPPORTED`). Its `endpoint`, `region`, `addressing` and `signing_service` are empty for
  a database: the location is in the params. A plan with `access` declares envelope format version 6,
  by that design's rule, so an older reader refuses it by name instead of dropping the field.
- **`WireScanBinding.schema`** holds the columns the reader learned. At execution the scan compares the
  database's columns with it and refuses a change with `DATABASE_SCHEMA_CHANGED`, naming the first
  column that differs. It never reads a renamed or retyped column under the old type.
- **The pushdown gate** is `SHAPED`, with the comparison bits and `allow_in_list` and `allow_and_recurse`
  set. The collation and float rules of [Pushdown](#pushdown) are applied by the kind when it opens the
  scan, owned by the kind's package: the gate hands it the conjuncts it accepted, and the kind writes only
  the exact ones. For Postgres and MySQL they depend on the column's collation, which the reader learns
  with the schema; the column's collation travels as a param, `collation.<column>` (STR). As built, MySQL
  needs no such param: its kind reads the collations when it opens the scan (slice 10). SQLite needs none
  either: its pushed text comparisons name `BINARY` themselves ([Pushdown](#pushdown)).
- **Packages** (**PROPOSED**): `db_source` (the shared pieces: param keys, the type-mapping refusals, the
  pushed-`WHERE` renderer per dialect, Arrow batch building, the error codes), `db_source_sqlite`,
  `db_source_postgres`, `db_source_mysql`, and the client `mysql_wire`. The Postgres client changes land
  in `db_postgres/wire`, and the SQLite read functions in `db_sqlite`, the packages that own them.

### How it flows

1. **Reader.** The Python reader parses the connection string, sends any password through the credential
   calls, builds a scan of the database kind, and runs the zero-row probe through `komira_plan_stream`
   to learn the columns and collations, refusing an unmapped type by name. The engine's learn pass
   calls the kind's `learn_binding(params, credential, reactor)`, the `ScanMorselResolver` method that
   gives a kind the plan binding's credential name and the reactor the engine drives (a kind starts
   no runtime of its own); its default is `build_binding` plus the name. On Postgres the probe is
   Parse and Describe only.
2. **Frame verbs.** Each verb adds a node to the plan. Nothing is read.
3. **Optimize.** Projection, filters and the row limit are pushed into the scan as for any kind with a
   `SHAPED` gate. No optimizer rule is specific to a database *(a decision: the gate and the classify
   hook already carry every choice this design makes)*.
4. **Plan splits, at execution.** The kind's `plan_splits` (`src/scan_resolver`, **EXISTS** contract)
   opens the snapshot and cuts the splits ([Parallel reads](#parallel-reads)). This is "the execution's
   one read of the kind's store".
5. **Read.** Each split opens its connection, joins the snapshot, runs its one statement and fills Arrow
   batches of the morsel size. The engine above it applies the whole filter again.
6. **Close.** When every split has ended, or the run is cancelled, the snapshot's transaction ends and
   every connection closes. A cancelled Postgres read sends a `CancelRequest` on a new connection, the
   only way to stop a `COPY` early ([protocol-flow](https://www.postgresql.org/docs/current/protocol-flow.html)).

### One snapshot per scan

A scan returns the table as of one moment, never a mix of before and after a concurrent write.

| engine | how |
|---|---|
| SQLite | one connection runs the whole scan inside one read transaction (`BEGIN`, then the first `SELECT`, which is where SQLite takes the snapshot; built for `partition_on` as a statement stepped to its first row and left unfinished, which holds the transaction open the same way). In WAL mode the reader keeps its snapshot while writers commit; in rollback-journal mode its shared lock holds writers off until it ends ([wal.html](https://www.sqlite.org/wal.html)). A locked database waits up to a fixed busy timeout and then fails with `DATABASE_BUSY` *(5 seconds, the `BUSY_TIMEOUT` default on DuckDB's current SQLite page; to confirm for 1.5.6)* |
| Postgres | a coordinating connection runs `BEGIN ISOLATION LEVEL REPEATABLE READ READ ONLY` and `SELECT pg_export_snapshot()`, and stays open for the scan. Every split's connection runs `BEGIN ISOLATION LEVEL REPEATABLE READ READ ONLY` and `SET TRANSACTION SNAPSHOT '<id>'` before its `COPY`. The snapshot is "available for import only until the end of the transaction that exported it" ([functions-admin](https://www.postgresql.org/docs/current/functions-admin.html)), which is why the coordinator stays open. DuckDB describes the same scheme for its parallel Postgres scan *(to confirm for 1.5.6)* |
| MySQL | one connection, `START TRANSACTION WITH CONSISTENT SNAPSHOT, READ ONLY` at `REPEATABLE READ`. The snapshot "applies only to InnoDB" (MySQL 8.4 Reference Manual, "START TRANSACTION, COMMIT, and ROLLBACK Statements"); a table of another storage engine is refused by name (`DATABASE_SNAPSHOT_UNAVAILABLE`, naming the table and its engine): reading it would break the rule above. DuckDB reads such tables, so this is a parity gap, as an unmapped type is (decision 16) |

- **Two scans of one database in one plan** share nothing in the first slices: a self-join reads the
  table twice, under two snapshots. On Postgres one exported snapshot could serve every scan of one
  database in a plan; that is a later, internal change.

### Parallel reads

| engine, shape | splits |
|---|---|
| SQLite, table or query | one split. Several connections would each take their own snapshot, which breaks the rule above, and SQLite's snapshot-sharing API needs a compile option (`SQLITE_ENABLE_SNAPSHOT`) the pinned build does not set *(inferred from `third_party/sqlite/BUCK`'s flags)* |
| SQLite, `partition_on` | `partition_num` ranges on one connection, read in order: the partitions are the user's request and the answer is the same, but they do not run in parallel |
| Postgres, table | page ranges: `WHERE ctid >= '(a,0)' AND ctid < '(b,0)'`, 1000 pages per split, the last range open-ended because `relpages` is an estimate. This is DuckDB's scheme (`pg_pages_per_task = 1000`, `pg_use_ctid_scan = true`) *(to confirm for 1.5.6)*. Every split imports the exported snapshot. A view, a foreign table or a partitioned parent has no `ctid` range to cut and is read in one split *(inferred; a partitioned table's partitions are later work)* |
| Postgres, query | one split, or `partition_num` ranges with `partition_on`, each importing the snapshot |
| MySQL, table or query | one split. MySQL cannot share a snapshot between connections, so parallel splits would read different moments. `partition_on` is refused by name (`DATABASE_PARTITION_UNSUPPORTED`) |

- **Connections per scan** are bounded by the session's worker count and by a fixed cap of 8 *(a
  decision: DuckDB's cap is 64; komira starts lower so that one scan cannot take a small server's
  connection slots)*. The cap is a constant, not a setting, until a user asks (rule B20).
- **One thread, the caller's reactor.** A Postgres read drives every split connection on the
  reactor its caller passes, on the calling thread: it starts no thread and no runtime
  ([work_stealing_runtime.md](work_stealing_runtime.md), "A library never picks or starts a
  runtime"). The splits' COPYs run at once on the server and are read as their data comes; the
  decoding of their rows into Arrow batches runs on that one thread, one split's batch at a time.
- **Split order and results.** Splits carry no order the answer depends on: a read without a sort has
  no defined row order, in DuckDB as in komira.

## Where reading stops and writing starts

komira-ai/komira#2335 owns every call that changes a database. This design stops at the scan. The line:

| this design (read) | komira-ai/komira#2335 (write) |
|---|---|
| `read_sql`, `read_sql_query`, `read_sql_table`, `kpl.read_database`, `kpl.read_database_uri` | `DataFrame.to_sql` (built, for SQLite), `kpl` `write_database` |
| the connection strings of [Connection strings](#connection-strings-and-credentials), parsed by the SDK | the same strings, parsed the same way |
| a read-only transaction; the reader opens SQLite read-only | a write transaction and its all-or-nothing rule |
| the type mapping from the database | the type mapping into the database, and its refusals |

- Rank 87 (copy a table between databases) and rank 90 (slowly changing dimension) need both halves.
  After this design's slices they stay `partial`: the read half works, and the page shows the write
  through the database's own driver, as rank 90 does today.
- A write target for a database will be a new arm of `WireWriteTarget` with its own `access`, which
  is additive *(inferred from [credentials_and_writes.md decision 4](credentials_and_writes.md#4-the-plan-a-location-and-a-credential-name-never-a-value))*.
  Nothing in this design's plan shape blocks it.

## Errors

The codes follow the credentials design's convention ([decision 11](credentials_and_writes.md#11-error-shapes)):
each has a step, and the message grammar of [Connection strings](#connection-strings-and-credentials).
The Python class of each is an existing `KomiraError` class
([python_package.md decision 9](python_package.md#9-errors)), except the rows marked `DatabaseError`,
a new class that needs the owner's yes ([Questions for the owner](#questions-for-the-owner), question 5);
without it, those rows raise `KomiraError` itself.

| code | when | step | Python class |
|---|---|---|---|
| `DATABASE_TYPE_UNSUPPORTED` | a column's database type has no mapping ([Column types](#column-types)) | `bind` | `UnsupportedOperation` |
| `DATABASE_VALUE_UNREPRESENTABLE` | an infinite date, a NaN DECIMAL, a zero MySQL date, a value outside DuckDB's range | `execute` | `DatabaseError` |
| `DATABASE_VALUE_TYPE_MISMATCH` | a SQLite value's storage class disagrees with its column's declared type | `execute` | `DatabaseError` |
| `DATABASE_TABLE_NOT_FOUND` | the table or schema does not exist; the message lists none of the database's other names | `bind` | `DatabaseError` |
| `DATABASE_TABLE_AMBIGUOUS` | a table or schema name matches two names of the database that differ only in case | `bind` | `DatabaseError` |
| `DATABASE_SCHEMA_CHANGED` | the table's columns differ from the ones the reader learned | `execute` | `DatabaseError` |
| `DATABASE_QUERY_NOT_ONE_RESULT` | a query text with more than one statement or result set | `bind` | `DatabaseError` |
| `DATABASE_BUSY` | a SQLite file stayed locked past the busy timeout | `bind` or `execute` | `DatabaseError` |
| `DATABASE_FILE_NOT_A_DATABASE` | the path is a file of another format | `bind` | `DatabaseError` |
| `DATABASE_LOCATION_REFUSED` | a connection string komira does not read: a scheme other than `sqlite`, `postgresql`, `postgres` or `mysql`; a libpq `key=value` string; a query parameter other than `sslmode` on Postgres, or any on SQLite or MySQL; an `sslmode` other than `verify-full` or `require`; a Unix-socket host; a SQLite path starting with `file:` | `bind` | `UnsupportedOperation` |
| `DATABASE_AUTH_FAILED`, `DATABASE_AUTH_METHOD_UNSUPPORTED` | the server refused the login (Postgres SQLSTATE `28P01` or `28000`, MySQL error 1045), or offers only a method komira does not speak (`md5`, cleartext, `mysql_native_password`) | `bind` or `execute` | `CredentialsError` |
| `DATABASE_TLS_REQUIRED`, `DATABASE_TLS_VERIFY_FAILED` | the server refused TLS (Postgres `N` to `SSLRequest`, MySQL without `CLIENT_SSL`), or its certificate failed `verify-full` | `bind` or `execute` | `StorageError` |
| `DATABASE_TRANSPORT` | connect failure, reset, timeout, end of stream mid-`COPY` | `bind` or `execute` | `StorageError` |
| `DATABASE_PROTOCOL_UNSUPPORTED` | a critical COPY header flag, a MySQL capability komira needs and the server lacks | `execute` | `DatabaseError` |
| `DATABASE_SNAPSHOT_UNAVAILABLE` | a MySQL table whose storage engine gives no consistent snapshot (not InnoDB) | `bind` | `UnsupportedOperation` |
| `DATABASE_PARTITION_UNSUPPORTED` | `partition_on` on MySQL, on a column that is not an integer column of the result (on SQLite: one whose declared type does not read as BIGINT, or no column of that exact name), or on a query that cannot be read as a subquery (on SQLite: one SQLite cannot prepare inside `SELECT * FROM (...)`, such as one ending in `;`) | `bind` | `UnsupportedOperation` |
| `DATABASE_SERVER_ERROR` | any other server error; the message carries its SQLSTATE or MySQL error number, not its text | `bind` or `execute` | `DatabaseError` |

- `bind` is the reader's call (its zero-row probe); `execute` is the terminal that runs the frame.
- Existing codes keep their meaning: `STORAGE_NOT_FOUND` (a missing SQLite file, which a read never
  creates), `STORAGE_ACCESS_DENIED` (a file komira may not open, such as a WAL database's missing `-shm`
  in a read-only directory), `STORAGE_MALFORMED` (bytes komira cannot frame), `STORAGE_URL_REFUSED` (a
  SQLite file at a URL), `CREDENTIAL_UNBOUND` (a server string with no password; a generated name on a
  job manager).
- A server's error text is not copied into the message, because Postgres and MySQL quote values and
  key fields in it (for example a duplicate key's value) *(inferred from their documented message
  forms)*. The SQLSTATE or error number is enough to look the error up.

## What must always hold

- **The plan holds no connection string.** The owner's condition: "the parsing has to be done in the
  Python SDK. The logical plan shouldn't support this kind of arbirary strings." So:
  - the SDK parses the string; the plan carries only the parsed, typed fields (the kind, `host`, `port`,
    `database` or `path`, the TLS mode, and the credential's name);
  - no plan field, no SDK-to-library call and no C ABI row takes a connection string, or a `key=value`
    string for the engine to parse;
  - a `host` or `database` value shaped like a connection string, or a SQLite path that starts with
    `file:` (which SQLite would read as a URI), is refused (`DATABASE_LOCATION_REFUSED`), in the SDK and
    again when the plan is decoded.
  - **The tests that hold it.** `test_uri_plan_has_only_typed_fields`: for each engine and each accepted
    string form, the plan the reader builds is byte-identical to a golden plan written from the typed
    fields alone, with the credential under the generated name; two strings that differ only in the
    password build byte-identical plans. `test_wire_has_no_connection_string_field`: the database scan
    kinds' param descriptors hold only the typed keys of [The plan](#the-plan), so a new free-form
    string param fails the test, and the decoder refuses a `host` or `database` holding `@`, `/`, `?`,
    `#`, `=`, a space or a scheme, and a `path` starting with `file:`, each with the full message
    asserted.
- **The database's query text is opaque.** The `query` param is sent to the database as written (with
  the one `partition_on` wrapping); komira never parses, optimizes or pushes into it.
- **No SDK holds database code.** Every driver and every read is in `libkomira.so`, reached through the
  plan and credential calls of the C API. The Python SDK's database steps are parsing a connection
  string into typed fields, resolving a SQLite path, naming the credential, and the probe through
  `komira_plan_stream`; it holds no driver.
- **Every database type komira reads is in a type table; every other is refused by name**
  ([Column types](#column-types)).
- **No credential value reaches a plan, a message or a log** ([Redaction](#redaction)).
- **A scan never mixes two snapshots** ([One snapshot per scan](#one-snapshot-per-scan)).
- **A pushed predicate never drops a row komira keeps** ([Pushdown](#pushdown)).

## How is it tested?

Every test is hermetic (rule T12): no network, no DNS, no fixed port, no real service. The welded tests
run in the pull request's check on the farm; the integration targets below run on the farm outside it.

### SQLite: files built in the test

- Each test builds its database file in the test's scratch directory through `db_sqlite`'s own
  library calls (`CREATE TABLE`, `INSERT`), then reads it through the scan kind. No fixture file is
  committed.
- WAL mode: a test opens a writer connection in WAL mode, starts a scan, commits a write mid-scan, and
  asserts that the scan returns the rows of before the write. A second test does the same in
  rollback-journal mode and asserts the writer waits.
- Every row of the type table, every declared-type rule (including `FLOATING POINT`, which contains
  `INT` and so reads as BIGINT, as DuckDB's first-match rule gives *(to confirm)*), and every
  `DATABASE_VALUE_TYPE_MISMATCH` storage class, each asserting the full message by equality (rule T13).
- Boundary cases: an empty table; a table with only NULLs; the 64-bit integer limits; a 16-byte BLOB
  that is not a UUID; a missing file (`STORAGE_NOT_FOUND`, and the file is still missing afterwards); a
  missing table (`DATABASE_TABLE_NOT_FOUND`); two tables whose names differ only in case
  (`DATABASE_TABLE_AMBIGUOUS`); a WAL database in a read-only directory with no `-shm` file
  (`STORAGE_ACCESS_DENIED`); a locked file (`DATABASE_BUSY`, with the busy timeout injected, never waited
  on in real time, rule T10); a query with two statements (`DATABASE_QUERY_NOT_ONE_RESULT`); a file that
  is not a database (`DATABASE_FILE_NOT_A_DATABASE`); `partition_on` over a column with NULLs and with
  values outside `partition_range`, asserting the rows equal one read's.

### Postgres and MySQL: a fake server on a socketpair

- `db_postgres` already tests its client against canned replies on a socketpair, with an in-process TLS
  session using `http_core`'s throwaway test certificate (`test_pg_connection_paths`, **EXISTS**). The
  database source tests use the same shape: an in-process fake server that answers the startup, SCRAM
  and COPY messages from bytes built by the test from the protocol specification.
- The binary COPY fixtures are written by a test helper from typed values (one encoder per OID, from the
  `*send` layouts), so a fixture says what it holds. Each decoder test also has the bytes for the
  boundary values: the integer limits, `numeric` with 38 digits and with 39, NaN, the date and
  timestamp infinities, the first and last day of DuckDB's range, a NULL in every column.
- The MySQL fake answers the v10 handshake, the TLS upgrade, the `caching_sha2_password` fast and full
  paths, and a text resultset, from bytes the test builds.
- Failure cases, each with its full message: the server refuses TLS; the server asks for MD5 or
  `mysql_native_password`; wrong password; a COPY header with a critical flag; a tuple with the wrong
  field count; a connection reset mid-COPY; an unmapped OID in the `RowDescription`; a schema that
  changed between the reader's call and the terminal; a cancelled scan (the fake asserts it received a
  `CancelRequest`); a snapshot import the server rejects; a certificate that fails `verify-full`
  (`DATABASE_TLS_VERIFY_FAILED`); a write in a query read, refused by the read-only transaction
  (`DATABASE_SERVER_ERROR`, SQLSTATE `25006`); a MyISAM table (`DATABASE_SNAPSHOT_UNAVAILABLE`).
- **Probe tests**: a reader's probe of a query read leaves the fake with no `COPY` or `COM_QUERY`
  received, only the describe step.
- **Snapshot tests are protocol tests**: the fake records every statement each connection sends, and
  the test asserts the coordinator's export, every split's `SET TRANSACTION SNAPSHOT` with the same id
  before its `COPY`, and the coordinator's `COMMIT` only after the last split.
- **Pushdown tests** build a frame, run it against the fake, and assert the exact remote SQL for each row
  of the pushdown table, and that a text range under a non-`C` collation, a PAD SPACE collation or a
  `bpchar` column, a float predicate, an `|` and any verb on a query read are not pushed. Each also asserts the frame's rows equal the rows of the same
  frame with pushdown turned off in the test build.
- One welded test drives the real TLS handshake against an in-process loopback listener on port 0.

### Connection strings

- `test_uri_plan_has_only_typed_fields` and `test_wire_has_no_connection_string_field`
  ([What must always hold](#what-must-always-hold)).
- A test per row of the string table and per refusal: each accepted form parses to its typed fields;
  each refused scheme, parameter, `sslmode` value, socket host, `file:` path, `key=value` string and
  connection object raises its code with the full message, which never contains the string as written.

### Redaction

- A test reads with a connection string whose password is a fixed marker, runs every failing path
  above, and asserts by exact equality that no message, no rendered plan (`komira_plan_render`) and no
  log record contains it, and that `repr(frame)` and `vars(frame)` do not hold it.
- The plan the reader builds is encoded and its bytes searched for the marker.

### What runs on the farm outside the check

- **`db_source_postgres_integration`** and **`db_source_mysql_integration`** run a pinned server from
  conda-forge packages, pinned by version and SHA-256 like every other native, started in the test's
  scratch directory with TLS on a loopback port the server is given at start. They are named
  `*_integration` targets that run on the farm, never in the pull request's check (rule B9). Until they
  have passed, a page says the engine is checked against the fake only. Where they run is a question for
  the owner. **EXISTS** for Postgres (slice 8): `//src/db_source_postgres:db_source_postgres_integration`
  runs PostgreSQL 17 ([third_party/postgresql](../../third_party/postgresql/README.md)) and is built and
  run on request (`./buck2 test`); no schedule runs it yet. **EXISTS** for MySQL (slice 11):
  `//src/db_source_mysql:db_source_mysql_integration` runs MySQL 9.7
  ([third_party/mysql](../../third_party/mysql/README.md)), with TLS required for every login, and is
  built and run on request the same way.
- **DuckDB parity.** The oracle runs the pinned DuckDB 1.5.6 with no network, and DuckDB's `sqlite`,
  `postgres` and `mysql` extensions are not part of the pinned build *(inferred from the oracle's
  `native_libs` and its no-network rule)*. To compare type mappings, the extension binaries must be
  pinned by URL and SHA-256 like any other native. For SQLite that makes every type-table row a parity
  test: the same file, DuckDB's column types and values and komira's. For Postgres and MySQL, parity
  needs the integration servers as well. Until the extensions are pinned, the type tables stay marked
  *to confirm*. **EXISTS** for SQLite (slice 2) and Postgres (slice 8): DuckDB's `postgres` extension
  cannot run inside an oracle action (its `.safe_mode` refuses an ATTACH of a Postgres database, and the
  server lives only while the test runs), so `db_source_postgres_integration` runs the pinned DuckDB
  itself with the extension loaded, against the server it starts, and compares the types and values
  of every type-table row, a query read, a read in `ctid` splits and one in `partition_on` ranges.
  **EXISTS** for MySQL (slice 11): `db_source_mysql_integration` runs the pinned DuckDB the same way
  with its `mysql` extension, and compares the types and values of every type-table row, a query read,
  a view, each pushed filter's rows, and what DuckDB reads for each value and type komira refuses.

### Python

- A test per reader argument row: the served values, and each refusal with its full message, among
  them `schema` on SQLite and MySQL, `columns` with a query, and `params` on Postgres and MySQL.
- New task pages for ranks 20, 86, 87 and 91 (none exists today: a `gap` task has no directory) build
  their SQLite file with the standard library's `sqlite3` and read it with komira's readers (the rank 87
  page writes its copy with `sqlite3`, the write half being komira-ai/komira#2335), so they run in
  the task check, which installs nothing but komira, pyarrow and protobuf. Their Postgres and MySQL
  fences say `ignore (<reason>)`, as rank 22's Postgres fence does today.
- The rank 90 page reads its history table back with `read_sql_table`; its probe for changing the table
  stays, because that is komira-ai/komira#2335.
- A test of the package asserts that it imports no database library: the read reaches the database only
  through `libkomira.so`.

### Why this list of cases is complete

It covers every branch this design names: each engine's open, authentication method and TLS mode; each
accepted and refused connection-string form; each type-table row and each refused type; each value
refusal; each split shape and each snapshot step; each pushdown row in both directions; each Python
argument's served and refused values; each error code. A case not in this list is a branch this design
does not have.

## Where is the code?

The packages this design adds or changes; a row marked **EXISTS** is built:

| package | change |
|---|---|
| `src/db_sqlite` | read-only open, `column_double`, `column_decltype`, `SqliteTableReader`; **EXISTS**: `SqlitePartition` and the reader's `partition=`, the ranges of a query read in one read transaction (slice 3); the pushed WHERE and LIMIT of a table read (`SqliteCondition`, slice 4) |
| `src/db_postgres/wire` (**EXISTS**, slice 5) | `PgCopyOutOp`, binary decoders, verified TLS by default; a `bpchar` value read without its trailing spaces (slice 8) |
| `src/mysql_wire` (new, **EXISTS**) | the MySQL client: handshake, verified TLS, `caching_sha2_password`, `COM_QUERY` and the text resultset (slice 9); `COM_STMT_PREPARE` and `COM_STMT_CLOSE` to learn a query's columns, and `COM_QUIT` (slice 10) |
| `src/db_source` (new, **EXISTS** in part) | params, type-mapping refusals, the pushed-`WHERE` renderer, batch building, error codes; built: the error codes, the table and query parameters, the fingerprint, the schema check and the SQLite path check (slice 2); the login a server kind asks for, `DbLogin` and `DbLoginSource` (slice 10) |
| `src/db_source_mysql` (new, **EXISTS**) | `komira.mysql.table` and `komira.mysql.query`, one split each (slice 10): the descriptors, the bindings, the type table, the prepare probe of a query, and one `START TRANSACTION WITH CONSISTENT SNAPSHOT, READ ONLY` at `REPEATABLE READ`, one text resultset and `COMMIT` per scan, on the reactor the engine passes (no runtime of its own); a table of an engine other than InnoDB refused; filter and `head` pushdown with the collation rule; `db_source_mysql_integration`, both kinds against the pinned server held to DuckDB's answers, a table's FLOAT read through a cast to DOUBLE and a TIMESTAMP read as a TIMESTAMP (slice 11) |
| `src/db_source_postgres` (new, **EXISTS**) | `komira.postgres.table` and `komira.postgres.query` (slice 6): the descriptors, the bindings, the Parse and Describe probe, and a scan in one `BEGIN ISOLATION LEVEL REPEATABLE READ READ ONLY` transaction; the query kind's partition params, and a scan of several splits (`ctid` page ranges of a table, `partition_on` ranges of a query) read on up to 8 connections that import the coordinator's exported snapshot (slice 7); `db_source_postgres_integration`, both kinds against the pinned server held to DuckDB's answers (slice 8) |
| `src/db_source_sqlite` (new, **EXISTS**) | `komira.sqlite.table` and `komira.sqlite.query` (slice 2), and the query kind's partition params (slice 3); filter and `head` pushdown into a table read (slice 4) |
| `src/so` (**EXISTS** in part) | the password credential kind (ABI kind 9) and its field rows (14 and 15) at ABI 1.15, and `SessionLogins`, the login source of the Postgres and MySQL kinds, which registers the Postgres kinds with the engine's worker count as their connection bound; `libkomira.so` links `db_source_postgres` (slices 6 and 7) and `db_source_mysql` (slice 10) |
| `python/komira` (**EXISTS**) | the SQLite, Postgres and MySQL connection-string parsers and the pandas readers on the three (slices 2, 6 and 10), and `komira.pl`'s two readers on SQLite (slice 3), on Postgres (slice 7) and on MySQL (slice 10) |

## Changes to other documents

This pull request adds this document only. Each change below lands with the slice that makes it true
(rule P10), so no document says something the code does not do yet:

| document | change | slice |
|---|---|---|
| [credentials_and_writes.md](credentials_and_writes.md) | "A source that fits later: a customer database" and its table row point here, and its sketch (`komira.postgres`, `komira.Password`, a SQL binding) gives way to the connection-string readers; decision 8 gains kind 9 and fields 14 and 15; decision 11 gains the database message form | 2 (the pointer), 6 (the rows) |
| [dataframe_surface.md](dataframe_surface.md) | the module table gains `read_sql`, `read_sql_query`, `read_sql_table` and `komira.pl`'s `read_database`, `read_database_uri`; decision 1's eager-name rule names its one exception | 2 and 3 |
| [dataframe_surface_verbs.md](dataframe_surface_verbs.md) | a row per reader, built or not | 2 and 3 |
| [python_package.md](python_package.md) | decision 9's class table gains the `DATABASE_*` codes, and `DatabaseError` if the owner approves it | 2 |
| [libkomira_run_abi.md](libkomira_run_abi.md) | the password credential kind and field rows | 6 |
| [databases.md](databases.md) | the `db_sqlite` and `db_postgres` sections name the read functions the sources use | 1 and 5 |
| [docs/tasks/catalogue.json](../tasks/catalogue.json) | the status moves in the slice table | 2, 11 |

## Decisions

Each is a case the issue does not settle, decided here with its reason.

1. **SQLite through the library, not the file**: WAL and locking make a direct reader a second SQLite.
2. **Postgres binary COPY**: one row per message streams, and binary values need no session settings.
3. **MySQL text resultset**: no prepare round trip, and exact decimal text.
4. **SQLite, then Postgres, then MySQL**: cost order, and SQLite proves the shared parts with no server.
5. **Frames only, by the owner's shape**: no SQL function, `ATTACH` or qualified name; every feature is
   a reader or a frame verb.
6. **The connection string is the one spelling**: no `komira.sqlite`, `komira.postgres`, `komira.mysql`,
   `komira.Password` or `tls=` public name. The SDK parses the string into typed fields and the password
   into a credential under a generated name (`uri.` and 16 hex digits), by the owner's ruling.
7. **A password credential holds the user name too**: one secret-store row is one login.
8. **TLS is verified by default**; Postgres's `sslmode` may say `verify-full` or `require`, MySQL takes
   no parameter in its first slice, and plaintext is refused.
9. **Pushdown keeps every row komira would keep**: text ranges need a byte-ordered collation; floats
   wait; a query read takes nothing pushed.
10. **`head(n)` pushes only through `ScanRequest.limit`, only with no filter**: no wire change.
11. **The query text is an opaque source parameter, never parsed by komira**, and read in one split; its
    one rewrite is the `partition_on` subquery.
12. **`read_database` and `read_database_uri` return a LazyFrame** in `komira.pl`, the one exception to
    the eager-name refusal, because polars has no lazy name to point at.
13. **`coerce_float=True` reads DECIMAL as float64 in the pandas readers**: that is pandas' answer for
    drivers that return `Decimal`; `False`, and the polars readers, keep DECIMAL.
14. **SQLite reads in one split**; Postgres splits by `ctid` under one exported snapshot; MySQL reads in
    one split, refuses `partition_on`, and refuses a table with no snapshot: a scan never mixes two
    snapshots.
15. **At most 8 connections per scan**, a constant.
16. **Every unmapped type is refused, including types DuckDB reads** (UUID, JSON, INTERVAL, arrays, enums):
    a refusal is a parity gap, a different type would be a different answer.
17. **Server error text is not copied into messages**: it can quote row values.
18. **Integration servers are named `*_integration` targets on the farm**, never in the check.
19. **Pushed values are literals on Postgres and MySQL, bound on SQLite; `params` is served on SQLite
    only**: `COPY` and `COM_QUERY` take no parameters, a fixed session setting makes one escaping rule
    complete for the values komira pushes, and komira never rewrites the user's query text to put
    `params` into it.
20. **A read-only WAL database with no usable `-shm` is refused**, never read with `immutable`: that flag
    tells SQLite the file never changes, which hides a concurrent writer's commits.
21. **The reader learns the columns with a zero-row plan through `komira_plan_stream`**: the C API takes
    plans, so no schema call is added.
22. **The TypeScript and Mojo SDKs get no database reader until their names are approved**: there is no
    pandas or polars spelling in those languages to mirror.
23. **A MySQL `TIMESTAMP` is a TIMESTAMP with no zone, holding the UTC time**: DuckDB's `mysql`
    extension types it TIMESTAMP, and the session's `+00:00` keeps its value the instant MySQL stores.
24. **A MySQL `FLOAT` is read whole or refused**: a table's column through a cast to `DOUBLE` in the
    `SELECT`; a query's, whose text komira does not rewrite, is refused by name, because the text
    resultset rounds it to 6 significant digits.

## Slices

Each slice is one pull request with its welded tests. A slice that changes the plan wire names its
cross-release test (rule B8).

| # | slice | tests | catalogue ranks it moves |
|---|---|---|---|
| 1 | `db_sqlite`: read-only open, `column_double`, `column_decltype`, the pointer-free `SqliteTableReader` into Arrow batches | the SQLite read tests above, without the scan kind | none |
| 2 | `db_source` and `db_source_sqlite`: the `komira.sqlite.table` and `.query` kinds (no `access`: SQLite kinds need none), the type table and its refusals, one snapshot, projection pushdown, the zero-row probe; the SDK's parser for `sqlite:` strings; the pandas readers `read_sql`, `read_sql_query`, `read_sql_table` on SQLite; the `DATABASE_*` codes SQLite raises | kind and type-table tests; WAL and lock tests; connection-string tests for `sqlite:`; every pandas argument row; new task pages 20, 86, 87 and 91; the DuckDB `sqlite` extension pinned for the oracle by URL and SHA-256, and every SQLite type-table row compared with it | 91 gap → works (SQLite's own SQL against the file with `read_sql_query`); 86 gap → partial (one of its three engines); 20 gap → partial (SQLite only); 87 gap → partial (the read half, from SQLite; the page writes with the target's own driver); 90 stays partial (its page reads the history back, and still changes it with `sqlite3`) |
| 3 | `kpl.read_database`, `kpl.read_database_uri` on SQLite, with `partition_on` | every polars argument row; `partition_on` gives the same rows as one read | none (20 stays partial: the polars form joins the pandas form) |
| 4 | filter and `head` pushdown into SQLite table reads, with the collation rule | the pushdown table, both directions | none |
| 5 | `db_postgres/wire`: `PgCopyOutOp`, the binary decoders, verified TLS by default, refusing MD5 and cleartext by name | fake-server COPY, decoder boundary and failure tests | none |
| 6 | the password credential kind (ABI kind 9, fields 14 and 15); `WireScanBinding.access = 17` and envelope format version 6; the SDK's parser for `postgresql:` strings; the `komira.postgres.table` and `.query` kinds with one split; the readers on Postgres; redaction tests | fake-server end-to-end tests; redaction tests; connection-string tests for `postgresql:`; ABI golden rows; `test_scan_binding_access_cross_release` (the previous release refuses a version-6 plan with `access` by name; the new release reads a version-5 plan with no `access`) | none: 86 and 20 stay partial, with two engines of three; 87 stays partial, now reading Postgres too |
| 7 | Postgres parallel reads: the exported snapshot, `ctid` splits, `partition_on` | snapshot protocol tests | none |
| 8 | `db_source_postgres_integration` on the farm, and the DuckDB `postgres` extension pinned for the integration test, which runs DuckDB itself (an oracle cannot attach a Postgres server) | the parity runs | none; turns *to confirm* rows into tested ones |
| 9 | `mysql_wire`: handshake, TLS, `caching_sha2_password`, text resultset | fake-server protocol tests | none |
| 10 | the SDK's parser for `mysql:` strings, the MySQL kinds, the readers on MySQL; pushdown with the MySQL collation rule | fake-server end-to-end tests; connection-string tests for `mysql:` | none: 86 and 20 stay partial until slice 11's integration run has passed |
| 11 | `db_source_mysql_integration` and the DuckDB `mysql` extension pinned for the integration test, which runs DuckDB itself (as slice 8 does) | parity runs | 86 partial → works and 20 partial → works: both are reads, every engine the question names reads, and the server engines have passed their integration runs. 87 and 90 stay partial |

Ranks 87 and 90 move to `works` only with komira-ai/komira#2335's write half.

## Questions for the owner

Each has a recommendation; the rest of the document is written to it. Already ruled, and written in:
the frame-only shape; connection strings parsed in the Python SDK; the database's query text as an
opaque source parameter; no DuckDB file.

1. **The pin of a database scan in an `OptimizedPlan`.** An `OptimizedPlan` must pin every scan
   ([optimized_plan_sources.md](optimized_plan_sources.md) §15.3.3), and "a stored `OptimizedPlan` reads
   the same data forever, or is refused by name once that data is gone". A database table has no
   snapshot that outlives a transaction. Recommendation: a new `ScanPin.resolved` arm,
   `DatabasePin database = 13 { bytes schema_digest = 1; }`, whose meaning is "the rows as of a snapshot
   the host takes when the run starts; the columns are pinned". The run record holds the snapshot read
   (Postgres `pg_current_snapshot()`, a SQLite file's data version, MySQL's GTID set). This is a named
   departure from "the same data forever", limited to database kinds; the alternative is that no
   database scan ever runs on a job manager. The first slices run in one process and do not need it.
2. **Cleartext password authentication over verified TLS on Postgres**, which token logins to managed
   databases use. Recommendation: refuse it in the first slices, and add it later with its own token
   source.
3. **Where the integration targets and the oracle's pinned extensions run**: on the farm on every merge
   to main, or on a schedule. Recommendation: on every merge to main, outside the pull request's check.
4. **The TypeScript and Mojo spellings.** pandas and polars have no TypeScript or Mojo names, so any
   reader there is komira-invented. Recommendation: pandas' three names in each language's casing,
   taking the same connection strings and returning that SDK's frame (`km.readSql`, `km.readSqlQuery`,
   `km.readSqlTable` in TypeScript; `km.read_sql`, `km.read_sql_query`, `km.read_sql_table` in Mojo),
   added when each SDK's frame surface lands. Until a yes, the read is Python only.
5. **The invented names below** (the first three rows; the fourth is question 4). Recommendation:
   approve them as they stand; without a yes, the `DatabaseError` rows of [Errors](#errors) raise
   `KomiraError` itself.
6. **Rank 91 answered by `read_sql_query`.** The catalogue asks to query a SQLite file with SQL; under
   the frame-only shape the SQL is SQLite's own, sent through `read_sql_query`. Recommendation: count it
   as `works`; komira's own SQL over the file follows with the SQL library. If the owner reads the
   question as komira SQL, slice 2 moves rank 91 to `partial` instead.

### Invented names

The names this design invents, as opposed to mirroring pandas or polars. Each needs the owner's yes.

| invented name | what it is | without a yes |
|---|---|---|
| `komira.DatabaseError` | the `KomiraError` subclass for a database's refusals of data and names | those errors raise `KomiraError` |
| the `DATABASE_*` error codes | the named codes of [Errors](#errors), in the credentials design's convention | none: a refusal by name needs a code |
| `uri.<16 hex digits>` | the credential name the SDK generates for a password taken from a connection string; it appears in messages | the name is needed to keep the password out of the plan |
| the TypeScript and Mojo reader names | question 4 | the read is Python only |

Every reader and argument name is pandas' or polars'. The scan kind names (`komira.sqlite.table` and the
rest) and plan params are wire names under rule B8, and the credential kind and field constants are C ABI
rows, not SDK names.
