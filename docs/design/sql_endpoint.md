# The SQL endpoint: `komira-sql`, one process that turns SQL into plans and serves clients

Status: design, not built. **EXISTS** names code on `main`; **PROPOSED** is new. Statements the author
deduced rather than read are marked *(inferred)*. Facts about other systems cite the page they were
read on and the version it holds for; a fact that could not be confirmed in a primary source is
marked *(unconfirmed)*.

SQL leaves the language SDKs (Python, TypeScript, Mojo) and libkomira's C API. A separate design,
`docs/design/sql_frontend.md` (in review as its own pull request; called "the split design" below),
takes SQL out of them and defines the SQL library that binds SQL text into a plan. This design defines
what replaces the split design's "SQL shell": the one SQL process, what a user runs, how clients
connect to it, and how it reuses the SQL library and libkomira's plan door. Running plans on a remote
job manager is parked; it has one short section at the end, and nothing here depends on it.

## 1. Summary

| item | design |
|---|---|
| the process | `komira-sql`, one binary. With no flag it is an interactive shell; `-c`, `-f` and `-init` run SQL and exit or continue, as DuckDB's CLI does; `-serve` also serves clients |
| the primary protocol | Arrow Flight SQL over gRPC (HTTP/2), the protocol of the ADBC Flight SQL driver and the Arrow Flight SQL JDBC driver |
| why that one | results are Arrow end to end; the drivers exist in every SDK language and for JDBC tools; cancel and progress are in the protocol; komira already has the Flight messages and a gRPC server |
| later, if asked | a Postgres wire listener for BI tools that speak only Postgres; nothing else is planned |
| the shell | in-process, like DuckDB's: it runs statements through the same session code the server runs, with no socket. It is not a client of the endpoint |
| sessions and catalogs | the process holds one catalog (attached sources, views, secrets) that every session sees, as one DuckDB database is shared by its connections; each session has its own settings, temporary views, prepared statements and runs. None of it is in libkomira |
| credentials | `CREATE SECRET` (DuckDB's spelling) puts a value in the process's secret store under a name; a plan carries only the name |
| results | Arrow record batches, streamed as the engine makes them: the Arrow C stream of the plan door becomes the `DoGet` stream |
| cancel and progress | `CancelFlightInfo` and a closed `DoGet` cancel the run; `PollFlightInfo` reports the run handle's progress; Ctrl-C cancels in the shell |
| the path | SQL text, then the SQL library (parse, bind), then a plan (`WirePlanEnvelope`), then libkomira's plan door. The engine optimizes and runs plans only |
| security defaults | listens on loopback only; every call needs a bearer token, which `-serve` generates unless one is given; another address needs an explicit flag, TLS and a token file |
| tests | the conformance corpus and the DuckDB comparison run in-process through the session library, every case; a slice of the corpus also runs through the endpoint on a loopback port, and its answers must equal the in-process ones byte for byte |

## 2. How DuckDB and the other engines expose SQL

The owner asked how DuckDB exposes its SQL endpoint, so that komira does the same. The answer, in short:
DuckDB is a library first. Every client links it, the CLI links it, and its local UI server runs inside
the process that started it. Since 1.5.3 DuckDB also has an official serving mode, Quack, started by
`duckdb -serve`. Quack's wire format is DuckDB's own serialization, it has no published specification,
and only DuckDB can be its client. So komira copies DuckDB's *process shape* (one binary, an
in-process shell, a `-serve` flag, a token made at start, loopback by default) and serves a protocol
other engines already speak.

### 2.1 DuckDB (newest release: 2.0.1)

DuckDB 2.0.0 is the current long-term release, with 2.0.1 the newest patch
([announcement](https://duckdb.org/2026/10/21/announcing-duckdb-200), DuckDB 2.0.0;
[releases](https://github.com/duckdb/duckdb/releases), 2.0.1).

- **The C API takes SQL text.** `duckdb_open_ext` makes the database instance, which owns the catalog;
  `duckdb_connect` makes a connection, which holds a session's transaction state; `duckdb_query` and
  `duckdb_prepare` take SQL. `duckdb_interrupt(connection)` cancels and `duckdb_query_progress(connection)`
  reports progress, from another thread. Results come out a chunk at a time (`duckdb_fetch_chunk`); the
  whole-result Arrow calls (`duckdb_query_arrow` and the rest) are deprecated, and per-chunk Arrow
  conversion (`duckdb_data_chunk_to_arrow`) is stable since 1.5.6
  ([C API](https://duckdb.org/docs/2.0/clients/c/api.html), DuckDB 2.0).
- **Every language client wraps that library in-process.** Python: `duckdb.sql` and the relational API,
  where a relation "is a piece of SQL text", a cursor is another connection to the same database, and
  `to_arrow_reader()` streams Arrow
  ([relational API](https://duckdb.org/docs/2.0/clients/python/relational_api.html),
  [DB-API](https://duckdb.org/docs/2.0/clients/python/dbapi.html), DuckDB 2.0). Node: `@duckdb/node-api`,
  whose bindings "adhere closely to DuckDB's C API", with `interrupt()` and `progress` over the C calls
  ([Node](https://duckdb.org/docs/2.0/clients/node_neo/overview.html), 2.0.1;
  [source](https://github.com/duckdb/duckdb-node-neo/blob/main/api/src/DuckDBConnection.ts)). JDBC:
  `Statement.cancel()` interrupts the connection
  ([source](https://github.com/duckdb/duckdb-java/blob/main/src/main/java/org/duckdb/DuckDBPreparedStatement.java),
  duckdb-java 2.0.1.0). ADBC: libduckdb itself exports an ADBC driver entry point, `duckdb_adbc_init`;
  `StatementSetSqlQuery` takes SQL and the result is an Arrow C stream; there is no plan input
  (`StatementSetSubstraitPlan` is not supported)
  ([ADBC](https://duckdb.org/docs/2.0/clients/adbc.html), DuckDB 2.0).
- **The CLI is in-process.** It links the engine. `-c COMMAND` runs one command and exits, `-f FILENAME`
  runs a script and exits, `-init FILENAME` runs a script at start, `-csv`, `-json` and the other output
  flags set the output mode, `-ui` starts the UI, `-serve [quack[:SECRET]]` serves the opened database,
  and `-connect [TYPE[:SECRET]]` connects the shell to a remote one
  ([CLI arguments](https://duckdb.org/docs/2.0/clients/cli/arguments.html), DuckDB 2.0). Arrow is not
  an output mode ([output formats](https://duckdb.org/docs/2.0/clients/cli/output_formats.html)).
- **The UI extension runs a local HTTP server inside the process.** `-ui`, `CALL start_ui()` or
  `CALL start_ui_server()` start it on port 4213; queries run in the DuckDB instance that started it
  ([ui extension](https://duckdb.org/docs/2.0/core_extensions/ui.html), DuckDB 2.0). The server binds
  `localhost`, answers `POST /ddb/run`, `/ddb/interrupt` and `/ddb/tokenize` only when the `Origin`
  header is the local URL, and sends results in a binary form close to DuckDB's in-memory chunks
  ([source](https://github.com/duckdb/duckdb-ui/blob/main/src/http_server.cpp), duckdb-ui main). It is
  an API for its own browser app, not for other clients.
- **Quack is DuckDB's official client-server protocol.** `CALL quack_serve('quack:localhost')`, or
  `duckdb -serve`, listens on port 9494 and returns a generated `auth_token` (or uses the one given);
  the server refuses to bind anything but a local hostname unless `allow_other_hostname = true`; clients
  use plain HTTP for `localhost`, `127.0.0.1` and `::1` and HTTPS otherwise; a client attaches with
  `ATTACH 'quack:...' AS qk (TOKEN '...')` and `CONNECT qk` routes the whole session to the server
  ([Quack overview](https://duckdb.org/docs/2.0/quack/overview.html), DuckDB 2.0). Quack was introduced
  in 1.5.3; its FAQ says it is in beta with breaking changes expected, that it is exclusive to DuckDB,
  and that its payload is DuckDB's internal serialization, the same code as the write-ahead log, not
  Arrow ([Quack FAQ](https://duckdb.org/quack/faq), read for DuckDB 2.0). The overview documents no
  cancel or progress, and no wire specification is published *(unconfirmed: none was found)*.
- **Community extensions serve DuckDB over other protocols.** `httpserver` answers SQL over HTTP with
  ClickHouse-style format names (`JSONEachRow`, `CSV`), Basic auth or an `X-API-Key` header, and no
  Arrow ([httpserver](https://duckdb.org/community_extensions/extensions/httpserver), for DuckDB 2.0.1).
  `duckflight` serves Postgres wire, Flight SQL, Arrow IPC over HTTP and Quack at once, and requires TLS
  off loopback; its core source is not public
  ([duckflight](https://duckdb.org/community_extensions/extensions/duckflight), 0.2.x;
  [repository](https://github.com/sidequery/duckflight-extension)). GizmoSQL is a Flight SQL server over
  DuckDB with TLS, password login and JWTs, used from ADBC, JDBC and ODBC; its README says it is in
  maintenance mode ([GizmoSQL](https://github.com/gizmodata/gizmosql), 1.42.5). `airport` is the other
  direction: DuckDB as a client of Flight servers, over plain Flight, not Flight SQL
  ([airport](https://duckdb.org/community_extensions/extensions/airport)). Postgres-wire fronts exist
  (buenavista, a Python proxy; duckgres, whose README says it is discontinued)
  ([buenavista](https://github.com/jwills/buenavista), [duckgres](https://github.com/PostHog/duckgres)).
- **MotherDuck.** The DuckDB client attaches `md:` with a token; queries over local data run in the
  local DuckDB and queries over MotherDuck or cloud storage run in the service, and a join of the two is
  split between them ([connecting](https://motherduck.com/docs/key-tasks/authenticating-and-connecting-to-motherduck/authenticating-to-motherduck/),
  [architecture](https://motherduck.com/docs/concepts/architecture-and-capabilities/)). It also serves a
  Postgres wire endpoint that takes *DuckDB* SQL, with the token as the password and TLS required; it
  has no `pg_*` functions and describes third-party tool support as early
  ([Postgres endpoint](https://motherduck.com/docs/sql-reference/postgres-endpoint/), read on the
  current docs). The `md:` protocol itself is not documented *(unconfirmed)*.

### 2.2 The other engines

- **Arrow Flight SQL.** SQL and metadata commands ride in Flight's RPCs over gRPC: `GetFlightInfo` on
  `CommandStatementQuery` answers a `FlightInfo` whose tickets `DoGet` turns into Arrow IPC streams;
  prepared statements are actions plus `DoPut` to bind parameters; `CommandStatementUpdate` and
  `CommandStatementIngest` return row counts; metadata is `CommandGetCatalogs`, `GetDbSchemas`,
  `GetTables`, `GetTableTypes`, `GetSqlInfo`, `GetXdbcTypeInfo` and the key commands; transactions,
  savepoints and session options are optional
  ([Flight SQL](https://arrow.apache.org/docs/format/FlightSql.html), Arrow 26.0.1;
  [FlightSql.proto](https://github.com/apache/arrow/blob/main/format/FlightSql.proto)). Cancel is the
  Flight action `CancelFlightInfo` (the older `CancelQuery` is deprecated since Arrow 13.0.0);
  `PollFlightInfo` returns the endpoints so far and an optional progress from 0.0 to 1.0; session
  options are marked experimental; authentication is a `Handshake` token, header middleware or mutual
  TLS, with no header name fixed by the specification
  ([Flight](https://arrow.apache.org/docs/format/Flight.html), Arrow 26). Clients with no new code: the
  ADBC Flight SQL driver, usable from C, C++, Go, Python, R and the other driver-manager languages, with
  a `grpc+tcp://` or `grpc+tls://` URI, username and password, an `authorization` header, OAuth 2.0 or
  mutual TLS; it has no bulk ingestion
  ([ADBC Flight SQL driver](https://arrow.apache.org/adbc/current/driver/flight_sql.html), ADBC 25;
  [ADBC 25](https://arrow.apache.org/blog/2026/10/26/adbc-25-release/)); the Arrow Flight SQL JDBC
  driver, `jdbc:arrow-flight-sql://HOST:PORT` with `user`, `password` or `token`, and so DBeaver and
  other JDBC tools ([JDBC driver](https://arrow.apache.org/java/main/flight_sql_jdbc_driver.html), read
  on the docs of the main branch; the current release number was not read). An ODBC driver exists from
  Dremio under the LGPL ([Dremio ODBC](https://docs.dremio.com/current/client-applications/drivers/arrow-flight-sql-odbc-driver));
  an Apache one was donated as a library to build a driver from, and an installable release of it was
  not found *(unconfirmed)*. Engines that serve it: Dremio
  ([JDBC page](https://docs.dremio.com/current/client-applications/drivers/arrow-flight-sql-jdbc-driver),
  Dremio 26.1), Apache Doris since 2.1
  ([Doris](https://doris.apache.org/docs/db-connect/arrow-flight-sql-connect)), ClickHouse (below),
  GizmoSQL and duckflight over DuckDB (above), and DataFusion's `arrow-flight` crate, which ships a
  `FlightSqlService` server trait ([arrow-flight](https://docs.rs/arrow-flight/latest/arrow_flight/sql/index.html),
  60.2.0).
- **ClickHouse.** The HTTP interface (port 8123) takes SQL in the URL or body; a `FORMAT` clause picks
  the output (`ArrowStream` among them); auth is Basic or `X-ClickHouse-User` and `X-ClickHouse-Key`;
  `session_id` groups statements; progress is in `X-ClickHouse-Progress` headers; a running query does
  not stop when the connection is lost ([HTTP](https://clickhouse.com/docs/interfaces/http), read on the
  current docs). The native TCP protocol (port 9000) has Data, Progress and Cancel packets in
  ClickHouse's own block format, for ClickHouse's own clients
  ([native protocol](https://clickhouse.com/docs/native-protocol/basics)). ClickHouse also serves MySQL
  wire, Postgres wire ("plain-text passwords" or SCRAM-SHA-256), gRPC and Arrow Flight SQL; its Flight
  SQL server answers `CommandStatementQuery`, the metadata commands, prepared statements,
  `CommandStatementIngest` and `CancelFlightInfo`, with a Basic-to-bearer handshake
  ([interfaces](https://clickhouse.com/docs/interfaces/arrowflight),
  [Postgres](https://clickhouse.com/docs/interfaces/postgresql)). Its Power BI connector over Flight SQL,
  through the ADBC driver, is in public preview and needs ClickHouse 26.5 or later
  ([announcement](https://clickhouse.com/blog/power-bi-arrow-flight-connector-public-preview)).
- **The Postgres wire protocol (v3).** Startup, SCRAM-SHA-256 or cleartext authentication, TLS by
  `SSLRequest`; simple and extended queries; each result column has a Postgres type OID and comes as
  text or binary per column, chosen by the client's format codes, and sent row by
  row; there is no columnar format; cancel is a `CancelRequest` on a *new*
  connection carrying the backend's key; protocol 3.2 (PostgreSQL 18) lengthened that key
  ([message flow](https://www.postgresql.org/docs/current/protocol-flow.html),
  [overview](https://www.postgresql.org/docs/current/protocol-overview.html), PostgreSQL current docs).
  There is no progress message. It unlocks `psql`, pgjdbc, psycopg, node-postgres, psqlODBC and the BI
  tools built on them. The cost is that tools introspect with Postgres's own catalog queries:
  datafusion-postgres ships a separate `pg_catalog` emulation crate, duckgres stubs `pg_*` tables, and
  MotherDuck's endpoint has no `pg_*` functions
  ([datafusion-postgres](https://github.com/datafusion-contrib/datafusion-postgres), 0.19.0;
  [duckgres](https://github.com/PostHog/duckgres)); no tool vendor's own page listing the queries it
  sends was read *(unconfirmed)*. Row encoding costs: the paper "Don't Hold My Data Hostage" found that
  moving a large result can take longer than computing it
  ([abstract](https://duckdb.org/library/dont-hold-my-data-hostage/), VLDB 2017), and the ADBC
  PostgreSQL driver builds Arrow on the client from `COPY` binary rows
  ([ADBC PostgreSQL driver](https://arrow.apache.org/adbc/current/driver/postgresql.html), ADBC 25).
- **Spark Connect.** The client sends an unresolved logical plan as protocol buffers over gRPC
  (`ExecutePlan`), and results come back as Arrow batches inside the response stream; port 15002, `sc://`
  URLs; no built-in authentication in the docs, an optional shared bearer token in the server
  ([overview](https://spark.apache.org/docs/latest/spark-connect-overview.html), Spark 4.3.0;
  [PreSharedKeyAuthenticationInterceptor](https://github.com/apache/spark/blob/master/sql/connect/server/src/main/scala/org/apache/spark/sql/connect/service/PreSharedKeyAuthenticationInterceptor.scala)).
  `Interrupt` cancels by operation or tag, `ExecutionProgress` reports stages, and SQL text enters as
  `Relation.sql` ([base.proto](https://github.com/apache/spark/blob/master/sql/connect/common/src/main/protobuf/spark/connect/base.proto),
  master). It is the closest analogue of "a client builds a plan and a server runs it", but its plan is
  Spark's plan and its SQL is Spark's dialect, and B21 holds komira to DuckDB's answers. Sail, a
  non-JVM engine, serves it ([Sail](https://github.com/lakehq/sail)).
- **The Spark Thrift server** is HiveServer2: Thrift RPC on port 10000 (or Thrift over HTTP), Hive JDBC
  and `beeline`; NONE, LDAP, PAM, CUSTOM or Kerberos auth; results as Thrift row sets, not Arrow;
  `CancelOperation` cancels ([distributed SQL engine](https://spark.apache.org/docs/latest/sql-distributed-sql-engine.html),
  Spark 4.3.0; [RowSetUtils](https://github.com/apache/spark/blob/master/sql/hive-thriftserver/src/main/scala/org/apache/spark/sql/hive/thriftserver/RowSetUtils.scala)).
- **Trino.** `POST /v1/statement` with SQL text returns JSON pages; the client follows `nextUri` until it
  is absent and sends `DELETE` to `nextUri` to cancel; `statementStats` in each page carries progress;
  session state travels in `X-Trino-*` request and response headers
  ([client protocol](https://trino.io/docs/current/develop/client-protocol.html), Trino 484). The
  spooling protocol puts segments in object storage; its shipped encodings are `json`, `json+zstd` and
  `json+lz4`, with no Arrow encoding released
  ([properties](https://trino.io/docs/current/admin/properties-client-protocol.html), Trino 484; an
  open pull request proposes one, [trinodb/trino#31721](https://github.com/trinodb/trino/pull/31721)).
  Auth is password, OAuth 2.0, Kerberos, certificate, JWT or header, all over TLS
  ([authentication types](https://trino.io/docs/current/security/authentication-types.html)).

### 2.3 The comparison

"Cost" is the work to serve the protocol from komira, given what is on `main`: an HTTP/1.1, HTTP/2 and
TLS server (`http_server`), gRPC, gRPC-Web and Connect dispatch (`connect`), the Flight messages and a
Flight server for the broker (`flight`, `flight_server`), Arrow IPC, a protobuf codec, a Postgres wire
v3 *client* (`db_postgres`) and bearer-JWT middleware (`http_auth`). The broker's Flight server answers
only `GetFlightInfo`, `DoGet` and `DoPut`; `Handshake`, `PollFlightInfo` and `DoAction` would be new. The costs are estimates *(inferred)*.

| engine | protocol | clients with no new code | cancel | progress | results | cost for komira |
|---|---|---|---|---|---|---|
| DuckDB | C API, language clients, ADBC entry point | in-process only | `duckdb_interrupt` | `duckdb_query_progress` | chunks; Arrow per chunk | not a server protocol: komira's C API already is this layer, for plans |
| DuckDB | ui extension, local HTTP | its own browser app | `POST /ddb/interrupt` | polling and events | DuckDB chunk bytes | not a protocol for others |
| DuckDB | Quack (HTTP, port 9494) | DuckDB only | not documented | not documented | DuckDB internal serialization | high: an unpublished, beta format of DuckDB's internals; only DuckDB benefits |
| DuckDB community | `httpserver` (ClickHouse-style HTTP) | curl and HTTP libraries | not documented | none | JSON, CSV | low, but row text and no cancel |
| ClickHouse | HTTP (8123) | curl, ClickHouse drivers, BI connectors; `ArrowStream` readers | `KILL QUERY`; not on disconnect | response headers | any format, `ArrowStream` included | low for the transport; ClickHouse's parameters and system tables are what its clients expect |
| ClickHouse | native TCP (9000) | ClickHouse's own clients | Cancel packet | Progress packets | native blocks | high: a new codec with a long revision history |
| Postgres wire | v3 (5432) | psql, pgjdbc, psycopg, node-postgres, psqlODBC, BI tools | `CancelRequest` on a new connection | none | rows, text or binary | medium for drivers (the message codec, SCRAM and TLS exist as a client); large for BI tools (`pg_catalog`, `SET`/`SHOW`, Postgres dialect) |
| Arrow Flight SQL | gRPC (HTTP/2) | ADBC driver (C, C++, Go, Python, R, ...), JDBC driver and JDBC tools, ODBC via Dremio's driver | `CancelFlightInfo`; closing `DoGet` | `PollFlightInfo` progress | Arrow IPC | low to medium: transport, Flight messages, `DoGet` and IPC exist; new are the `FlightSql.proto` messages, `PollFlightInfo` and `DoAction` (cancel), a static-token check, command dispatch, prepared statements and metadata answers |
| Spark | Spark Connect (gRPC) | PySpark and Scala Connect clients | `Interrupt` | `ExecutionProgress` | Arrow batches | high: Spark's plan and SQL dialect, against B21 |
| Spark | Thrift server (HiveServer2) | Hive JDBC, beeline, ODBC | `CancelOperation` | status polling | Thrift row sets | high: no Thrift codec here, row sets, SASL |
| Trino | REST (`/v1/statement`) | Trino CLI, JDBC, Python, Go, JS clients | `DELETE nextUri` | `statementStats` | JSON rows | medium: HTTP exists; JSON row encoding, Trino types and the Trino dialect its clients send |

### 2.4 The choice: Arrow Flight SQL

1. **It is Arrow on the wire.** libkomira's result is already an Arrow C stream, and the IPC encoder that
   writes `FlightData` exists. No row encoding, no type mapping to another system's types, and the
   answer a client reads is the bytes the engine made. Every other protocol with broad clients
   (Postgres, Trino, ClickHouse HTTP by default, Thrift) converts to rows.
2. **Clients exist in every SDK language without komira code.** The ADBC Flight SQL driver gives Python,
   Go, C, C++, R, Rust and the rest an Arrow-native client, and the JDBC driver gives DBeaver and JDBC
   tools. After the split a Python or TypeScript user who wants SQL needs no SQL in the SDK: they use the
   ADBC driver against `komira-sql -serve`.
3. **Cancel and progress are part of the protocol**, and they map one to one onto the run handle that
   exists (`komira_run_cancel`, `komira_run_progress`).
4. **It is the protocol engines like komira already serve**: ClickHouse, Dremio, Doris, and over DuckDB,
   GizmoSQL and duckflight. It is not invented and not owned by one engine.
5. **It is the cheapest to build here.** The transport, the Flight messages, `DoGet` and Arrow IPC
   exist; the bearer middleware of `http_auth` verifies JWTs, and the endpoint's static-token check is
   new (slice E5).
6. **Quack is not an option for the wire**: copying it means reimplementing DuckDB's internal
   serialization from source, for a protocol in beta with no specification, which only DuckDB speaks.
   What komira copies from Quack is the shape: `-serve`, a generated token, loopback by default, a flag
   to listen elsewhere, TLS off loopback.

**Later, only if users ask: Postgres wire.** It reaches BI tools that speak nothing else (Tableau and
Power BI have Postgres connectors *(inferred, not read on their vendors' pages)*; Flight SQL reaches
them only through ODBC or, for ClickHouse, a preview connector). It
would be a second listener over the same sessions, and it brings the `pg_catalog` and dialect work
above. MotherDuck's endpoint shows the cheaper version: Postgres wire carrying DuckDB SQL, with no
`pg_*` emulation, and tool support that is only partial. Nothing else is planned: Trino, Spark and
ClickHouse protocols carry those engines' dialects and parameters, and HTTP with JSON rows is what the
ADBC driver already replaces.

## 3. The end state: what a user runs

### 3.1 The shell

```sh
komira-sql                                   # interactive, in-process
komira-sql -c "select zone, sum(fare) from 'trips.parquet' where fare > 10 group by zone"
komira-sql -csv -f report.sql > report.csv   # run a script, CSV out, exit
komira-sql -init setup.sql                   # run setup.sql, then interactive
```

The flags are DuckDB CLI's, with the same meanings: `-c COMMAND`, `-f FILENAME`, `-init FILENAME`,
`-no-stdin`, and the output modes `-csv`, `-json`, `-jsonlines`, `-line`, `-list`, `-markdown`,
`-table`, `-box` and `-duckbox` (the default, as in DuckDB). An unknown flag is refused by name and the process exits with status
2. Dot commands are DuckDB's where komira has the same thing (`.mode`, `.read`, `.output`, `.once`,
`.timer`, `.help`, `.exit`); any other is refused by name. Ctrl-C cancels the running statement (a
second Ctrl-C with nothing running exits). An error prints `<step>: <reason>` with the code, as the
split design fixes.

**The shell is in-process** (DuckDB's shape), not a client of the endpoint:

- one command, nothing else running, no port and no token;
- Ctrl-C reaches the run handle directly;
- the same session library runs statements in the shell and in the server (section 4), so they answer
  the same, and a test holds that (section 7).

A shell that connects to a remote `komira-sql -serve` (DuckDB's `-connect`) is left for later (open
question 4); until then any Flight SQL client does it, for example the ADBC driver from Python.

### 3.2 The endpoint

```sh
komira-sql -serve                            # shell, and serve on loopback
komira-sql -serve -no-stdin -init setup.sql  # serve only: run setup.sql, then serve until stopped
```

On start, `-serve` prints one line to standard error with the address and the token:

```text
serving Flight SQL on grpc+tcp://localhost:32010 token=<generated>
```

A client, with no komira code:

```python
import adbc_driver_flightsql.dbapi as flightsql

with flightsql.connect("grpc+tcp://localhost:32010",
                       db_kwargs={"adbc.flight.sql.authorization_header": "Bearer " + token}) as conn:
    with conn.cursor() as cur:
        cur.execute("select zone, sum(fare) as fare from trips group by zone")
        table = cur.fetch_arrow_table()
```

and JDBC, for DBeaver and the like: `jdbc:arrow-flight-sql://localhost:32010?token=<token>&useEncryption=false`.

`-serve` flags (flags, not environment variables, per S2):

| flag | meaning | default |
|---|---|---|
| `-serve [URI]` | serve Flight SQL at `URI`: `grpc+tcp://HOST:PORT`, or `grpc+tls://HOST:PORT` | `grpc+tcp://localhost:32010` (port: open question 2) |
| `-token-file PATH` | read the bearer token from `PATH` (one line); the file must not be readable by others | generate 32 random bytes, base64url, print them once on the start line |
| `-allow-other-hostname` | allow a `HOST` that is not loopback (Quack's `allow_other_hostname`) | off: any other host is refused at start |
| `-tls-cert PATH`, `-tls-key PATH` | the certificate and key for `grpc+tls://` | none |
| `-session-idle MINUTES` | close a session with no call for this long | 60 |

### 3.3 What exists

| part | what it is | accepts | produces |
|---|---|---|---|
| `libkomira` (**EXISTS**, changed by the split) | the engine, C API | plans, bound sources, credentials | Arrow C streams |
| `src/sql` (**EXISTS**; the split's SQL library) | tokenize, parse, bind | SQL text, a catalog | a plan |
| `src/sql_session` (**PROPOSED**; replaces the split's `src/sql_shell` library) | the process catalog, sessions, statement dispatch over the plan door | SQL text | Arrow C streams, counts, errors |
| `src/flightsql` (**PROPOSED**) | the `FlightSql.proto` messages, beside `flight` | bytes | messages |
| `src/sql_server` (**PROPOSED**) | the Flight SQL service on `connect` and `http_server`, bearer auth, session cookies | gRPC calls | calls into `sql_session` |
| `src/sql_cli` (**PROPOSED**) | `main`: flags, the shell, output modes, `-serve` | argv, stdin | the `komira-sql` binary |

One process, one binary. No second daemon, no separate server package to install.

## 4. How it works

### 4.1 The path of a query

```text
client (shell line, or Flight SQL GetFlightInfo / DoGet)
  -> sql_session: the session's settings, temporary views; the process catalog and secrets
  -> sql: tokenize, parse, bind against that catalog (Parquet footers read for schemas)
  -> plan_wire: WirePlanEnvelope (not optimized), scans naming bound sources and credential names
  -> libkomira: komira_plan_open (streamed) or komira_plan_stream_run (both PROPOSED), under a run handle
  -> optimize, lower, execute
  -> Arrow C stream -> the shell prints it, or sql_server sends it as FlightData
```

This is the split design's path with a session in front. The engine sees only plans; there is no SQL in
libkomira or in any SDK. The plan door calls are **PROPOSED** elsewhere: the split design's slice 1 adds
`komira_plan_stream_run`, and from [streaming_results.md](streaming_results.md) (`komira_plan_open`);
until `komira_plan_open` lands, the endpoint streams the batches of a materialised answer, and the
protocol does not change when it lands.

B21 says the job manager accepts only plans, never SQL text. `komira-sql` is not a job manager; it is
the front end that makes the plan, as each SDK's frame builder is.

### 4.2 Sessions and the catalog

DuckDB's model, kept: one database per process, shared by its connections.

- **The process catalog** holds attached sources and catalogs, views and secrets. Every session sees it.
  It is filled by statements, from `-init`, from the shell, or from a client: `ATTACH`, `DETACH`,
  `CREATE [OR REPLACE] VIEW`, `DROP VIEW`, `CREATE [OR REPLACE] SECRET`, `DROP SECRET`. It lives in memory
  and ends with the process; `-init` is how a server starts with the same state each time. There is no
  new on-disk catalog format.
- **A session** is one shell, or one Flight SQL session (section 5.2). It holds its settings (`SET`,
  `RESET`, `USE`), its temporary views (`CREATE TEMP VIEW`), its prepared statements and its runs. It has
  its own libkomira context, so runs of two sessions share nothing but the engine.
- **The spellings are DuckDB's**, where komira has the feature:

  ```sql
  CREATE SECRET raw_etl (TYPE s3, KEY_ID '<key id>', SECRET '<secret>', REGION 'eu-west-1',
                         SCOPE 's3://raw-events/');
  ATTACH 'warehouse' AS sales (TYPE iceberg, SECRET sales_oauth, URI 'https://catalog.example.com');
  CREATE VIEW orders AS SELECT * FROM 's3://raw-events/orders/*.parquet';
  SELECT region, sum(amount) FROM orders GROUP BY region;
  SELECT count(*) FROM sales.default.events;
  ```

  `CREATE SECRET` follows DuckDB's secrets manager: temporary by default, chosen for a path by the
  longest matching `SCOPE` ([secrets manager](https://duckdb.org/docs/2.0/configuration/secrets_manager.html),
  DuckDB 2.0); `ATTACH ... (TYPE iceberg, SECRET ..., URI ...)` follows DuckDB's Iceberg extension
  ([iceberg](https://duckdb.org/docs/2.0/core_extensions/iceberg/overview.html), DuckDB 2.0).
  `CREATE PERSISTENT SECRET` is refused by name: DuckDB stores persistent secrets unencrypted in the
  home directory (same page), and this design adds no store of secrets on disk.
- **A source is bound into each context by name.** When a session runs a statement, the sources and
  credentials its plan names are bound into that session's context (the split design's
  **PROPOSED** `komira_bind_source`, and the credential calls of ABI 1.2). The binder resolves names; the plan carries
  locations and credential names, as [credentials_and_writes.md](credentials_and_writes.md) decision 4
  fixes.

### 4.3 Credentials

- A secret's value enters only through `CREATE SECRET` (from `-init`, the shell, or a client over TLS
  or loopback). It goes to the process's `SecretStore` (**EXISTS** trait, `secret_store`) under its name,
  and into a session's context with `komira_credential_add`, `_set` and `_seal`.
- A plan carries the credential's name and never its value
  ([credentials_and_writes.md](credentials_and_writes.md) decision 4). No secret enters a plan, a log,
  `EXPLAIN` output or an error.
- `PROVIDER credential_chain` (DuckDB's spelling) is the `ambient` credential of decision 7 there.
- Listing secrets shows names, types and scopes; values are redacted, as `duckdb_secrets()` does.
- A statement holding a secret is never echoed: the shell does not write `CREATE SECRET` to its history,
  and the server never logs statement text.

### 4.4 Results, cancel and progress

- **Results stream as Arrow.** A query's Arrow C stream is read batch by batch and each batch is sent as
  one `FlightData` (`flight.encode_batch_flight_data`, **EXISTS**). The reader's pace is the engine's
  pace: HTTP/2 flow control holds the sender, and [streaming_results.md](streaming_results.md) holds
  the engine to its reader.
- **Cancel.** `CancelFlightInfo` on a statement's `FlightInfo`, or the client closing its `DoGet` stream,
  calls `komira_run_cancel` on that statement's run handle (closing the stream also releases it, which
  [streaming_results.md](streaming_results.md) §5.8 makes a cancel). The answer to `CancelFlightInfo` is
  `CANCELLED` when the run stopped, and `NOT_CANCELLABLE` when it had already ended. In the shell,
  Ctrl-C cancels.
- **Progress.** `PollFlightInfo` starts the statement and answers with `progress = done / total` from
  `komira_run_progress` while it runs, then the final `FlightInfo` with its ticket. A client that uses
  only `GetFlightInfo` and `DoGet` gets no progress and loses nothing. The shell prints no progress in
  its first slice; Ctrl-C is its control.
- **Errors** are gRPC statuses with komira's text: a refusal before execution (`parse`, `bind`,
  `optimize`, `lower`) is `INVALID_ARGUMENT`, a cancel is `CANCELLED`, `STREAM_LIMIT_REACHED` is
  `RESOURCE_EXHAUSTED`, any other failure at `execute` is `UNKNOWN`; the message is
  `<CODE>: <step>: <reason>`, the text libkomira's last error holds today, so a client sees the same
  refusal the shell prints.

## 5. The Flight SQL endpoint

### 5.1 What it serves

| RPC / command | answer |
|---|---|
| `GetFlightInfo(CommandStatementQuery)` | bind only: the schema from the binder and one endpoint whose ticket names the bound statement. Nothing runs yet |
| `DoGet(ticket)` | open the plan under a run handle and stream its batches |
| `PollFlightInfo(CommandStatementQuery)` | start the run, report progress, end with the ticket (section 4.4) |
| `DoAction(CancelFlightInfo)` | cancel the run (section 4.4) |
| `DoPut(CommandStatementUpdate)` | catalog statements (`ATTACH`, `CREATE VIEW`, `CREATE SECRET`, `SET`, ...), `COPY ... TO` and `CREATE TABLE AS`; the answer is a row count (0 for a catalog statement) |
| `DoAction(CreatePreparedStatement)`, `ClosePreparedStatement`, `GetFlightInfo(CommandPreparedStatementQuery)` | prepared statements without parameters: bound once, run per `DoGet`. The JDBC driver runs every statement this way *(inferred from the driver's use of prepared statements; to be confirmed when the slice is built)* |
| `CommandGetCatalogs`, `GetDbSchemas`, `GetTables`, `GetTableTypes` | answered from the process catalog and the session's views, as Arrow, without the engine |
| `CommandGetSqlInfo` | server name and version, `FLIGHT_SQL_SERVER_CANCEL` true, `FLIGHT_SQL_SERVER_TRANSACTION` none, bulk ingestion false, Substrait false |
| `CommandGetXdbcTypeInfo` | the Arrow types komira returns |
| `SetSessionOptions`, `GetSessionOptions`, `CloseSession` | the session's settings; `CloseSession` ends it |
| anything else (`CommandStatementIngest`, Substrait plans, transactions, savepoints, the key commands, `DoExchange`) | `UNIMPLEMENTED`, and `GetSqlInfo` says so |

Statements are SQL in komira's dialect, which is DuckDB's (B21). The endpoint does not translate other
dialects.

### 5.2 Sessions on the wire

The Flight SQL specification leaves the session mechanism to the implementation, "typically" RFC 6265
cookies ([Flight SQL](https://arrow.apache.org/docs/format/FlightSql.html)). The endpoint sets one cookie,
`komira_session`, on the first call that has none; later calls that carry it belong to that session. A
call without one gets a new session. A session ends on `CloseSession`, when its idle time passes
`-session-idle`, or when the process ends; its runs are cancelled and its prepared statements and
temporary views go with it. A cookie names a session only together with a valid token: a cookie from
another token's session is refused.

### 5.3 Security defaults

- **Loopback only by default.** `-serve` binds `localhost`; any other host is refused at start, naming
  the flag, unless `-allow-other-hostname` is given (Quack's rule).
- **A token, always.** Every call carries `authorization: Bearer <token>`; the comparison is constant
  time; a missing or wrong token is `UNAUTHENTICATED` with no other detail. On loopback too: another
  user of the same machine can reach a loopback port. The token is generated at start unless
  `-token-file` is given (Quack generates one too).
- **Off loopback, TLS and a token file are required.** With `-allow-other-hostname`, the URI must be
  `grpc+tls://` with `-tls-cert` and `-tls-key`, and `-token-file` must be given; any of them missing is
  refused at start. There is no self-signed default (Quack makes one,
  [Quack overview](https://duckdb.org/docs/2.0/quack/overview.html)): a client could only accept it by
  turning verification off.
- **gRPC only.** `connect` also answers gRPC-Web and Connect, which a browser page can send; the SQL
  endpoint accepts only `application/grpc` content types, so a web page cannot drive it.
- **One principal.** Whoever holds the token may run any statement, as Quack's default authorization
  allows all SQL *(unconfirmed: read in a summary of the Quack overview, not quoted)*. Users and roles are later (section 9).

## 6. Statements that are not queries

| statement | where it runs |
|---|---|
| `ATTACH`, `DETACH`, `CREATE/DROP VIEW`, `CREATE/DROP SECRET`, `SET`, `RESET`, `USE` | `sql_session` only |
| `SHOW TABLES`, `DESCRIBE`, `SHOW` | `sql_session`, answered from the catalog and the binder |
| `EXPLAIN` | bind, then `komira_plan_render` |
| `COPY ... TO` | a plan with a write target, through the plan door (the split design's slice 4 for `PARTITION_BY`) |
| `CREATE TABLE ... AS` | the split design's rule: run the query, write a Parquet file under the process's scratch directory, attach it as the table |

## 7. Tests, and how the corpus keeps its tests

- **The DuckDB side does not change.** The conformance corpus's answers are written and checked by the
  pinned DuckDB as build actions that use no komira code
  ([komira_sql_conformance](../../src/tests/conformance/komira_sql_conformance/README.md)).
- **Every case runs in-process through `sql_session`**, the runner the split design puts in its SQL
  package (its slices 5, 6 and 8), held to the committed answer or its line in `refusals.tsv` and
  `differences.tsv`. That needs no socket, so the whole corpus stays a unit test.
- **The endpoint runs a slice of the corpus.** A Mojo test in `sql_server` starts the service in-process
  on `127.0.0.1` port 0 (hermetic, T12), and runs one case of every corpus through a Flight SQL client
  written for the test over the `grpc` client and the `flightsql` messages. Each answer must equal the
  in-process answer byte for byte. This is what holds the shell and the endpoint to the same answers.
- **Protocol tests** in `sql_server`, each named by the behaviour it holds: a call without a token, with
  a wrong token, and with another session's cookie is refused; a cancel during `DoGet` ends the stream
  with `CANCELLED` and frees the run; closing `DoGet` early cancels; `PollFlightInfo` progress only
  grows and ends at 1.0; an unknown command is `UNIMPLEMENTED`; a gRPC-Web request is refused; a session
  past its idle time is gone and its runs cancelled; a secret's value appears in no error text, compared
  by exact equality (T13).
- **Start-up tests** in `sql_cli`: a non-loopback host without `-allow-other-hostname`, `grpc+tcp://` off
  loopback, a missing key or certificate, and a token file readable by others are each refused with the
  flag named and exit status 2.
- **Interoperability with the real drivers** (ADBC and JDBC) is open question 5: they are not Mojo, and
  T11 and B5 keep Python and Java tests out of the per-change check.

## 8. Order of work

Each slice is one pull request, adds before it removes, and keeps every existing test. Slices E1 and E2
need only `main`; the rest need the split design's slices named.

| # | slice | needs | test that proves it |
|---|---|---|---|
| E1 | `src/flightsql`: the `FlightSql.proto` messages the endpoint serves, encode and decode; in `src/flight`, the Flight messages it lacks (`PollInfo`, `CancelFlightInfoRequest` and its result, `Action`, `Result`) | - | round trips against bytes made from the upstream `.proto`; field numbers pinned |
| E2 | catalog statements in `src/sql`'s grammar: `ATTACH`, `DETACH`, `CREATE/DROP VIEW`, `CREATE/DROP SECRET`, `SET`, `RESET`, `USE`, `SHOW`, `DESCRIBE`; `CREATE PERSISTENT SECRET` refused by name | - | parser tests per statement, and the refusal |
| E3 | `src/sql_session`: the process catalog, sessions, secrets into contexts by name, statement dispatch (the split's slice 5, with the catalog in the process instead of the shell) | split 1, 3, 5 | the split's corpus-slice differential test, run through a session; a two-session test: a temporary view of one is not seen by the other, an `ATTACH` of one is |
| E4 | `src/sql_cli`: the shell with DuckDB's flags (the split's slice 7, in this package) | E3, split 1, split 7 | process tests: `-c`, `-f`, `-init`, output modes, an unknown flag, Ctrl-C on a long query |
| E5 | `src/sql_server`: the static bearer-token check, cookies, `application/grpc` only, `CommandStatementQuery`, `DoGet`, `GetSqlInfo`, the metadata commands; loopback only | E1, E3 | the corpus slice through the endpoint equals the in-process answers; the token, cookie, gRPC-Web and unknown-command tests |
| E6 | cancel and progress: `CancelFlightInfo`, `DoGet` close, `PollFlightInfo` | E5, split 1, `komira_plan_open` | the cancel and progress tests of section 7 |
| E7 | prepared statements without parameters, `CommandStatementUpdate`, `GetXdbcTypeInfo`, session options | E5; split 4 for `COPY ... PARTITION_BY` | statement tests per command |
| E8 | `-serve` in `komira-sql`: the flags of section 3.2, TLS, the start-up refusals, `-session-idle` | E4, E5 | the start-up tests of section 7; the idle-session test |
| E9 | interoperability with the ADBC and JDBC drivers (open question 5) | E8 | as decided there |
| E10 | the release of `komira-sql` (the split's slice 14), and its docs: the shell first, the endpoint in the next release when E8 has landed | E4; E8 for the endpoint | the split's install test, plus one query over the endpoint from the installed binary |

E1 and E2 can land in parallel with the split's slices 1 to 4. The split's slices 6, 8, 9 and 11 to 13
are unchanged in what they do; where they name the shell package, they mean `sql_session` (the runner,
the moved tests) or `sql_cli` (the binary).

## 9. Later

- **Running plans on a remote job manager** is parked. The seam is the plan door: a session submits a
  plan and reads an Arrow stream. A later design can give the session a second door, to a job manager
  that accepts an optimized plan, with credential names resolved where the run happens
  ([credentials_and_writes.md](credentials_and_writes.md) decision 5). Nothing in this design depends on
  it, and no flag or statement here names it.
- **Parameters** in prepared statements (`$1`, `?`), once the SQL library binds them.
- **Bulk ingest** (`CommandStatementIngest`) into a session-scoped table, if users load data through the
  endpoint.
- **Postgres wire**, as section 2.4 says.
- **A shell that connects to a server** (open question 4).
- **Users and roles** on the endpoint, through the same `http_auth` bearer middleware with verified JWTs.

## 10. Open questions for the owner

1. **Flight SQL as the one primary protocol?** Recommendation: yes, for the reasons of section 2.4.
   Postgres wire only if users ask for a BI tool that speaks nothing else.
2. **The default port.** Recommendation: 32010, the Flight SQL port Dremio documents, so client
   snippets for a Flight SQL server work unchanged; a clash is refused at start with the address named.
   The alternative is a port of komira's own.
3. **The binary's name.** Recommendation: `komira-sql`, the split design's name, one binary for the shell
   and the endpoint, as `duckdb` is both.
4. **A shell that connects to a server (DuckDB's `-connect`)?** Recommendation: not now. The ADBC driver
   already gives every language a client; add `-connect` when someone needs the shell's output modes
   against a server.
5. **How to test against the real ADBC and JDBC drivers?** Recommendation: one integration target on
   the build farm, outside the per-change check (B9), that runs the corpus slice through the ADBC
   driver manager from C, with the Flight SQL driver pinned by version and hash. The JDBC driver is
   checked by hand at release until a need for more shows.
6. **Serve Quack too, so DuckDB can `ATTACH 'quack:...'` komira?** Recommendation: no, until Quack has
   a published wire specification and leaves beta; then decide again.
7. **Persistent catalog state?** Recommendation: no new format. `-init setup.sql` is the persistent
   state, and secrets in it come from the provider chain or a file the user protects.
8. **Do the SDKs keep any SQL?** The split design recommends none. Recommendation: none, and the SDK docs
   show the ADBC driver against `komira-sql -serve` for users who want SQL from Python or TypeScript.
